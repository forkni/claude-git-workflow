#!/usr/bin/env bats
# tests/integration/pre_push_hook.bats - Integration tests for the pre-push hook
# Verifies hooks read CGW_LOCAL_FILES from .cgw.conf at runtime and bug #5
# (unanchored regex causing substring matches) is fixed.
# Runs: bats tests/integration/pre_push_hook.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'

setup() {
  create_test_repo_with_remote
  mkdir -p "${TEST_REPO_DIR}/scripts/git"
  cp "${CGW_PROJECT_ROOT}/scripts/git/_common.sh" "${TEST_REPO_DIR}/scripts/git/_common.sh"
  cp "${CGW_PROJECT_ROOT}"/scripts/git/_lib_*.sh "${TEST_REPO_DIR}/scripts/git/"
  cp "${CGW_PROJECT_ROOT}/scripts/git/_config.sh" "${TEST_REPO_DIR}/scripts/git/_config.sh"
  cp "${CGW_PROJECT_ROOT}/hooks/pre-push" "${TEST_REPO_DIR}/.git/hooks/pre-push"
  chmod +x "${TEST_REPO_DIR}/.git/hooks/pre-push"
  git -C "${TEST_REPO_DIR}" checkout development
}

teardown() {
  cleanup_test_repo
}

# Helper: bypass pre-commit by using --no-verify so we can craft a "bad" commit
# and let the pre-push hook be the one to catch it.
_bypass_commit() {
  local msg="$1"
  git -C "${TEST_REPO_DIR}" commit --quiet --no-verify -m "${msg}"
}

@test "pre-push blocks a commit containing CLAUDE.md (default config)" {
  echo "# Claude" > "${TEST_REPO_DIR}/CLAUDE.md"
  git -C "${TEST_REPO_DIR}" add CLAUDE.md
  _bypass_commit "docs: leak CLAUDE.md"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"local-only"* ]] || [[ "${output}" == *"CLAUDE.md"* ]]
}

@test "pre-push picks up .cgw.conf edits at runtime" {
  echo 'CGW_LOCAL_FILES="notes.md"' > "${TEST_REPO_DIR}/.cgw.conf"
  echo "scratch" > "${TEST_REPO_DIR}/notes.md"
  git -C "${TEST_REPO_DIR}" add notes.md .cgw.conf
  _bypass_commit "docs: leak notes.md (per .cgw.conf)"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"notes.md"* ]] || [[ "${output}" == *"local-only"* ]]
}

@test "pre-push anchoring: a path containing 'logs' as substring is NOT blocked (bug #5 regression)" {
  # Bug #5: the old `grep -E "${LOCAL_FILES_PATTERN}"` was unanchored, so
  # "logs/" matched any path containing "logs" (e.g. "src/logs_helper.py").
  echo 'CGW_LOCAL_FILES="logs/"' > "${TEST_REPO_DIR}/.cgw.conf"
  mkdir -p "${TEST_REPO_DIR}/src"
  echo "def helper(): pass" > "${TEST_REPO_DIR}/src/logs_helper.py"
  git -C "${TEST_REPO_DIR}" add .cgw.conf src/logs_helper.py
  _bypass_commit "feat: add logs_helper.py"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -eq 0 ]
}

@test "pre-push allows a clean conventional commit" {
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "feat: add feature.txt"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -eq 0 ]
}

@test "pre-push blocks non-conventional commit message" {
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "wip: bad prefix"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"non-conventional"* ]] || [[ "${output}" == *"format"* ]]
}

# ── subject hard cap (CGW_COMMIT_SUBJECT_HARD_LEN / CGW_ENFORCE_SUBJECT_LENGTH) ─

# _long_word N: N copies of "a" (the subject text after the "feat: " prefix).
_long_word() {
  printf 'a%.0s' $(seq 1 "$1")
}

@test "pre-push blocks a conventional subject over the hard cap" {
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "feat: $(_long_word 73)"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"hard cap"* ]]
  [[ "${output}" == *"73 chars"* ]]
}

@test "pre-push allows a conventional subject exactly at the hard cap" {
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "feat: $(_long_word 72)"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -eq 0 ]
}

@test "pre-push with CGW_ENFORCE_SUBJECT_LENGTH=0 warns about an oversized subject but pushes" {
  echo 'CGW_ENFORCE_SUBJECT_LENGTH="0"' > "${TEST_REPO_DIR}/.cgw.conf"
  git -C "${TEST_REPO_DIR}" add .cgw.conf
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: advisory subject cap"
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "feat: $(_long_word 80)"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"not enforced"* ]]
}

@test "pre-push does not apply the subject cap on a freeform branch" {
  echo 'CGW_FREEFORM_MESSAGE_BRANCHES="up/*"' > "${TEST_REPO_DIR}/.cgw.conf"
  git -C "${TEST_REPO_DIR}" add .cgw.conf
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: configure freeform branches"
  git -C "${TEST_REPO_DIR}" push --quiet origin development
  git -C "${TEST_REPO_DIR}" checkout --quiet -b up/x
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "Present $(_long_word 90)"

  run git -C "${TEST_REPO_DIR}" push origin up/x
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"hard cap"* ]]
}

@test "pre-push allows pushing a commit that only deletes a tracked local-only file (bug #7 regression)" {
  # Reproduce: user adds file to CGW_LOCAL_FILES, git rm --cached, commits via core.hooksPath=/dev/null,
  # then pushes. pre-push was using git diff-tree --name-only with no --diff-filter, so it saw the
  # deletion as "CLAUDE.md present in commit" and blocked the push.
  echo "# Claude" > "${TEST_REPO_DIR}/CLAUDE.md"
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null add CLAUDE.md
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet -m "chore: leak CLAUDE.md"
  # Bypass hook to seed remote with the leak commit (testing push of the *removal*, not the add)
  git -C "${TEST_REPO_DIR}" push --no-verify --quiet origin development
  git -C "${TEST_REPO_DIR}" rm --cached CLAUDE.md
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet -m "chore: untrack CLAUDE.md"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -eq 0 ]
}

@test "pre-push CGW_EXTRA_PREFIXES from .cgw.conf is honored at runtime" {
  echo 'CGW_EXTRA_PREFIXES="cuda"' > "${TEST_REPO_DIR}/.cgw.conf"
  echo "feature" > "${TEST_REPO_DIR}/cuda_feat.txt"
  git -C "${TEST_REPO_DIR}" add cuda_feat.txt .cgw.conf
  _bypass_commit "cuda: enable runtime extra prefix"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -eq 0 ]
}

# ── CGW_FREEFORM_MESSAGE_BRANCHES ───────────────────────────────────────────

@test "pre-push allows a freeform-branch commit with a non-conventional message" {
  echo 'CGW_FREEFORM_MESSAGE_BRANCHES="up/*"' > "${TEST_REPO_DIR}/.cgw.conf"
  git -C "${TEST_REPO_DIR}" add .cgw.conf
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: configure freeform branches"
  git -C "${TEST_REPO_DIR}" push --quiet origin development
  git -C "${TEST_REPO_DIR}" checkout --quiet -b up/x
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "Present track_anything count as a one-channel CHOP"

  run git -C "${TEST_REPO_DIR}" push origin up/x
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"CGW_FREEFORM_MESSAGE_BRANCHES"* ]]
}

@test "pre-push still blocks the same non-conventional message on a non-freeform branch (regression)" {
  echo 'CGW_FREEFORM_MESSAGE_BRANCHES="up/*"' > "${TEST_REPO_DIR}/.cgw.conf"
  git -C "${TEST_REPO_DIR}" add .cgw.conf
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: configure freeform branches"
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "Present track_anything count as a one-channel CHOP"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"non-conventional"* ]] || [[ "${output}" == *"format"* ]]
}

@test "pre-push still blocks CLAUDE.md on a freeform branch (check [1] stays enforced)" {
  echo 'CGW_FREEFORM_MESSAGE_BRANCHES="up/*"' > "${TEST_REPO_DIR}/.cgw.conf"
  git -C "${TEST_REPO_DIR}" add .cgw.conf
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: configure freeform branches"
  git -C "${TEST_REPO_DIR}" push --quiet origin development
  git -C "${TEST_REPO_DIR}" checkout --quiet -b up/x
  echo "# Claude" > "${TEST_REPO_DIR}/CLAUDE.md"
  git -C "${TEST_REPO_DIR}" add CLAUDE.md
  _bypass_commit "Leak CLAUDE.md on an upstream branch"

  run git -C "${TEST_REPO_DIR}" push origin up/x
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"local-only"* ]] || [[ "${output}" == *"CLAUDE.md"* ]]
}

@test "pre-push resolves the freeform branch from REMOTE_REF when the local branch name differs" {
  echo 'CGW_FREEFORM_MESSAGE_BRANCHES="up/*"' > "${TEST_REPO_DIR}/.cgw.conf"
  git -C "${TEST_REPO_DIR}" add .cgw.conf
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: configure freeform branches"
  git -C "${TEST_REPO_DIR}" push --quiet origin development
  git -C "${TEST_REPO_DIR}" checkout --quiet -b local-topic
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "Present track_anything count as a one-channel CHOP"

  run git -C "${TEST_REPO_DIR}" push origin HEAD:refs/heads/up/x
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"CGW_FREEFORM_MESSAGE_BRANCHES"* ]]
}

@test "pre-push freeform exemption applies from a linked worktree via the .cgw.conf fallback" {
  create_test_worktree "up/x"
  # .cgw.conf is gitignored by configure.sh itself, so it exists ONLY in the
  # main worktree -- a linked worktree never gets its own copy checked out.
  echo 'CGW_FREEFORM_MESSAGE_BRANCHES="up/*"' > "${TEST_REPO_DIR}/.cgw.conf"
  [ ! -e "${TEST_WORKTREE_DIR}/.cgw.conf" ] # confirm the worktree really lacks its own copy

  echo "feature" > "${TEST_WORKTREE_DIR}/feature.txt"
  git -C "${TEST_WORKTREE_DIR}" add feature.txt
  git -C "${TEST_WORKTREE_DIR}" commit --quiet --no-verify -m "Present track_anything count as a one-channel CHOP"

  run git -C "${TEST_WORKTREE_DIR}" push origin up/x
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"CGW_FREEFORM_MESSAGE_BRANCHES"* ]]
}

@test "pre-push CGW_FREEFORM_MESSAGE_CHECK blocks a message rejected by the delegated command" {
  cat > "${TEST_REPO_DIR}/reject-ai-trailer.sh" <<'HOOK'
#!/usr/bin/env bash
grep -qi 'co-authored-by:.*claude' "$1" && exit 1
exit 0
HOOK
  chmod +x "${TEST_REPO_DIR}/reject-ai-trailer.sh"
  cat > "${TEST_REPO_DIR}/.cgw.conf" <<'CONF'
CGW_FREEFORM_MESSAGE_BRANCHES="up/*"
CGW_FREEFORM_MESSAGE_CHECK="reject-ai-trailer.sh"
CONF
  git -C "${TEST_REPO_DIR}" add .cgw.conf reject-ai-trailer.sh
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: configure freeform message check"
  git -C "${TEST_REPO_DIR}" push --quiet origin development
  git -C "${TEST_REPO_DIR}" checkout --quiet -b up/x
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  git -C "${TEST_REPO_DIR}" commit --quiet --no-verify -m "$(printf 'Present track_anything count as a one-channel CHOP\n\nCo-Authored-By: Claude <noreply@anthropic.com>')"

  run git -C "${TEST_REPO_DIR}" push origin up/x
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"CGW_FREEFORM_MESSAGE_CHECK"* ]]
}

# ── Charlie CI findings: exemption must not leak, and must never widen ────────
# .cgw.conf is written directly (not git add/commit) in the tests below so it
# survives every branch checkout, matching the linked-worktree test above --
# a tracked .cgw.conf disappears the moment `git checkout` lands on a branch
# that never had it in its tree.

@test "pre-push revalidates a freeform-branch commit once it reaches a non-freeform branch (leak regression)" {
  echo 'CGW_FREEFORM_MESSAGE_BRANCHES="up/*"' > "${TEST_REPO_DIR}/.cgw.conf"
  git -C "${TEST_REPO_DIR}" checkout --quiet -b up/x
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "Present track_anything count as a one-channel CHOP"
  git -C "${TEST_REPO_DIR}" push --quiet origin up/x

  git -C "${TEST_REPO_DIR}" checkout --quiet development
  git -C "${TEST_REPO_DIR}" merge --quiet --no-ff -m "chore: merge up/x" up/x

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"non-conventional"* ]] || [[ "${output}" == *"format"* ]]
}

@test "pre-push does not re-flag an already-vetted commit reaching main via merge, with the freeform feature enabled (no false positive)" {
  echo 'CGW_FREEFORM_MESSAGE_BRANCHES="up/*"' > "${TEST_REPO_DIR}/.cgw.conf"
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: add feature"
  git -C "${TEST_REPO_DIR}" push --quiet origin development

  git -C "${TEST_REPO_DIR}" checkout --quiet main
  git -C "${TEST_REPO_DIR}" merge --quiet --no-ff -m "chore: merge development" development

  run git -C "${TEST_REPO_DIR}" push origin main
  [ "${status}" -eq 0 ]
}

@test "pre-push blocks a non-conventional commit pushed via a tag ref from an unpushed freeform branch (regression)" {
  echo 'CGW_FREEFORM_MESSAGE_BRANCHES="up/*"' > "${TEST_REPO_DIR}/.cgw.conf"
  git -C "${TEST_REPO_DIR}" checkout --quiet -b up/x
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "Present track_anything count as a one-channel CHOP"

  run git -C "${TEST_REPO_DIR}" push origin up/x:refs/tags/v1
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"non-conventional"* ]] || [[ "${output}" == *"format"* ]]
}

@test "pre-push still blocks a non-conventional commit on main even with CGW_FREEFORM_MESSAGE_BRANCHES=\"*\" (guard)" {
  echo 'CGW_FREEFORM_MESSAGE_BRANCHES="*"' > "${TEST_REPO_DIR}/.cgw.conf"
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "Present track_anything count as a one-channel CHOP"

  run git -C "${TEST_REPO_DIR}" push origin main
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"ignored"* ]]
  [[ "${output}" == *"non-conventional"* ]] || [[ "${output}" == *"format"* ]]
}

# ── Autosquash subjects ───────────────────────────────────────────────────────
# The grammar accepts "fixup! <valid subject>" so that commit_enhanced.sh can
# make the commit. A fixup is fine on a feature branch, but it must be squashed
# before it reaches a guarded (source, target or protected) branch.

@test "pre-push allows a fixup! commit with a valid subject on a feature branch" {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feat/x
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "feat: add feature.txt"
  echo "more" >> "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "fixup! feat: add feature.txt"

  run git -C "${TEST_REPO_DIR}" push origin feat/x
  [ "${status}" -eq 0 ]
}

@test "pre-push blocks a fixup! commit on a feature branch when the rest is not conventional" {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feat/x
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "fixup! wip: feature"

  run git -C "${TEST_REPO_DIR}" push origin feat/x
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"non-conventional"* ]]
}

@test "pre-push blocks a fixup! commit pushed to main (a guarded branch)" {
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "feat: add feature.txt"
  echo "more" >> "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "squash! feat: add feature.txt"

  run git -C "${TEST_REPO_DIR}" push origin main
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"autosquash commit"* ]]
  [[ "${output}" == *"--autosquash"* ]]
  [[ "${output}" != *"no protected branch yet"* ]]
}

@test "pre-push blocks a fixup! commit that reaches main after a push to a feature branch" {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feat/x main
  echo "feature" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "feat: add feature.txt"
  echo "more" >> "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "fixup! feat: add feature.txt"
  git -C "${TEST_REPO_DIR}" push --quiet origin feat/x
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  git -C "${TEST_REPO_DIR}" merge --quiet --ff-only feat/x

  run git -C "${TEST_REPO_DIR}" push origin main
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"autosquash commit"* ]]
}

# A remote with no guarded branch has no vetted baseline: the first push of a guarded branch
# checks the whole history, and the refusal says how to publish an old commit.
_fresh_remote_with_old_fixup() {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feat/old main
  echo "old" >"${TEST_REPO_DIR}/old.txt"
  git -C "${TEST_REPO_DIR}" add old.txt
  _bypass_commit "feat: add old.txt"
  echo "more" >>"${TEST_REPO_DIR}/old.txt"
  git -C "${TEST_REPO_DIR}" add old.txt
  _bypass_commit "fixup! feat: add old.txt"
  local fresh="${TEST_TMPDIR}/fresh.git"
  git init --quiet --bare "${fresh}"
  git -C "${TEST_REPO_DIR}" remote remove origin
  git -C "${TEST_REPO_DIR}" remote add origin "${fresh}"
}

@test "pre-push blocks a fixup! from a remote feature branch on the first push of a guarded branch" {
  _fresh_remote_with_old_fixup
  git -C "${TEST_REPO_DIR}" push --quiet --no-verify origin feat/old
  # main is the guarded branch here (the fixture sets no source branch).
  git -C "${TEST_REPO_DIR}" checkout --quiet -B main feat/old
  echo "new" >"${TEST_REPO_DIR}/new.txt"
  git -C "${TEST_REPO_DIR}" add new.txt
  _bypass_commit "feat: add new.txt"

  run git -C "${TEST_REPO_DIR}" push origin main
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"autosquash commit"* ]]
  [[ "${output}" == *"origin has no protected branch yet"* ]]
}

@test "pre-push checks the whole history on an empty remote and says how to publish it" {
  _fresh_remote_with_old_fixup
  git -C "${TEST_REPO_DIR}" checkout --quiet -B main feat/old

  run git -C "${TEST_REPO_DIR}" push origin main
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"autosquash commit"* ]]
  [[ "${output}" == *"origin has no protected branch yet"* ]]
}

# ── Older libraries than the hook (hooks are shared by all worktrees) ─────────

@test "pre-push blocks when a library function it calls is missing" {
  printf '\nunset -f cgw_filter_local_files\n' >>"${TEST_REPO_DIR}/scripts/git/_common.sh"
  echo "feature" >"${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  _bypass_commit "feat: add feature.txt"
  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"does not match this hook: no cgw_filter_local_files"* ]]
}

@test "pre-push blocks a local-only file in a repo's first commit" {
  git -C "${TEST_REPO_DIR}" checkout --quiet --orphan fresh
  git -C "${TEST_REPO_DIR}" rm -r --quiet --cached .
  echo "# Claude" >"${TEST_REPO_DIR}/CLAUDE.md"
  git -C "${TEST_REPO_DIR}" add CLAUDE.md
  _bypass_commit "docs: first commit with CLAUDE.md"

  run git -C "${TEST_REPO_DIR}" push origin fresh
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"contains local-only files"* ]]
}

@test "pre-push blocks a local-only file that only a merge commit adds" {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b side
  echo "side" >"${TEST_REPO_DIR}/side.txt"
  git -C "${TEST_REPO_DIR}" add side.txt
  _bypass_commit "feat: add side.txt"
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  git -C "${TEST_REPO_DIR}" merge --quiet --no-ff --no-commit side
  echo "# Claude" >"${TEST_REPO_DIR}/CLAUDE.md"
  git -C "${TEST_REPO_DIR}" add CLAUDE.md
  _bypass_commit "chore: merge side"

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"contains local-only files"* ]]
  [[ "${output}" == *"CLAUDE.md"* ]]
}

@test "pre-push does not flag files a merge takes unchanged from a parent" {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b side
  echo "side" >"${TEST_REPO_DIR}/side.txt"
  git -C "${TEST_REPO_DIR}" add side.txt
  _bypass_commit "feat: add side.txt"
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  git -C "${TEST_REPO_DIR}" merge --quiet --no-ff -m "chore: merge side" side

  run git -C "${TEST_REPO_DIR}" push origin development
  [ "${status}" -eq 0 ]
}
