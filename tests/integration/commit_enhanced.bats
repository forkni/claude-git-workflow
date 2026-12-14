#!/usr/bin/env bats
# tests/integration/commit_enhanced.bats - Integration tests for commit_enhanced.sh (core: message, staging modes, local-only files, --only, lint/format)
# Runs: bats tests/integration/commit_enhanced.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'
load '_commit_common'

# ── No staged changes ─────────────────────────────────────────────────────────

@test "no staged changes exits 0 with no-changes message" {
  run _run_commit "\"feat: test\""
  # Script should exit 0 and mention no changes
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"No changes"* ]] || [[ "${output}" == *"nothing to commit"* ]] || \
    [[ "${output}" == *"no changes"* ]]
}

# ── Missing commit message ────────────────────────────────────────────────────

@test "missing commit message exits 1" {
  echo "test content" > "${TEST_REPO_DIR}/test_file.txt"
  git -C "${TEST_REPO_DIR}" add test_file.txt
  run _run_commit ""
  [ "${status}" -eq 1 ]
}

# ── Invalid commit prefix ─────────────────────────────────────────────────────

@test "invalid commit prefix warns in non-interactive mode" {
  echo "content" > "${TEST_REPO_DIR}/new_file.txt"
  git -C "${TEST_REPO_DIR}" add new_file.txt
  run _run_commit "\"wip: bad prefix\""
  # Non-interactive: should warn or fail — either warns about prefix or exits non-zero
  [[ "${output}" == *"prefix"* ]] || [[ "${output}" == *"format"* ]] || [ "${status}" -ne 0 ]
}

# ── Valid conventional commit ─────────────────────────────────────────────────

@test "valid conventional commit with staged file succeeds" {
  echo "feature content" > "${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  run _run_commit "--skip-lint \"feat: add feature file\""
  [ "${status}" -eq 0 ]
}

@test "valid conventional commit appears in git log" {
  echo "another feature" > "${TEST_REPO_DIR}/another.txt"
  git -C "${TEST_REPO_DIR}" add another.txt
  _run_commit "--skip-lint \"feat: add another file\""
  last_msg=$(git -C "${TEST_REPO_DIR}" log -1 --format="%s")
  [ "${last_msg}" = "feat: add another file" ]
}

# ── Autosquash subjects ───────────────────────────────────────────────────────
# The fixup! commit had to bypass the wrapper with raw `git commit --fixup`,
# because the format check refused it (non-interactive: abort).

@test "a fixup! commit passes the format check and rebase_safe.sh --autosquash folds it" {
  echo "one" >"${TEST_REPO_DIR}/a.txt"
  git -C "${TEST_REPO_DIR}" add a.txt
  _run_commit "--skip-lint \"feat: add a\""
  echo "two" >>"${TEST_REPO_DIR}/a.txt"
  git -C "${TEST_REPO_DIR}" add a.txt
  run _run_commit "--skip-lint \"fixup! feat: add a\""
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"conventional format"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" log -1 --format=%s)" = "fixup! feat: add a" ]

  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git' PROJECT_ROOT='${TEST_REPO_DIR}' CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/rebase_safe.sh' --squash-last 2 --autosquash --non-interactive
  "
  [ "${status}" -eq 0 ]
  [ "$(git -C "${TEST_REPO_DIR}" log -1 --format=%s)" = "feat: add a" ]
  [ "$(git -C "${TEST_REPO_DIR}" show HEAD:a.txt)" = $'one\ntwo' ]
}

@test "a fixup! commit before an invalid subject is still refused" {
  echo "x" >"${TEST_REPO_DIR}/b.txt"
  git -C "${TEST_REPO_DIR}" add b.txt
  run _run_commit "--skip-lint \"fixup! wip: b\""
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"conventional format"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" log -1 --format=%s)" = "feat: dev commit" ]
}

@test "an amend! commit needs a body that starts with a valid subject" {
  echo "x" >"${TEST_REPO_DIR}/b.txt"
  git -C "${TEST_REPO_DIR}" add b.txt
  run _run_commit "--skip-lint \"amend! feat: dev commit\""
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"amend! commit needs"* ]]
  run _run_commit "--skip-lint \"amend! feat: dev commit\" --body \"Detail only.\""
  [ "${status}" -eq 1 ]
  [ "$(git -C "${TEST_REPO_DIR}" log -1 --format=%s)" = "feat: dev commit" ]
  run _run_commit "--skip-lint \"amend! feat: dev commit\" --body \"feat: better subject\""
  [ "${status}" -eq 0 ]
}

# A lane that had to fix only a message after a squash ran a raw
# `git commit --amend -F` inside `git rebase --exec`: the wrapper refused an
# empty amend! commit ("No changes to commit").
@test "an amend! commit with nothing to commit is made empty and autosquash changes only the message" {
  echo "one" >"${TEST_REPO_DIR}/a.txt"
  git -C "${TEST_REPO_DIR}" add a.txt
  _run_commit "--skip-lint \"feat: add a\""
  local tree_before
  tree_before="$(git -C "${TEST_REPO_DIR}" rev-parse HEAD^{tree})"

  run _run_commit "\"amend! feat: add a\" --body \"feat: add the a file\" --body \"Detail.\""
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Message-only amend! commit"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" log -1 --format=%s)" = "amend! feat: add a" ]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse HEAD^{tree})" = "${tree_before}" ]

  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git' PROJECT_ROOT='${TEST_REPO_DIR}' CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/rebase_safe.sh' --squash-last 2 --autosquash --non-interactive
  "
  [ "${status}" -eq 0 ]
  [ "$(git -C "${TEST_REPO_DIR}" log -1 --format=%B)" = $'feat: add the a file\n\nDetail.' ]
  [ "$(git -C "${TEST_REPO_DIR}" log -1 --format=%s HEAD~1)" = "feat: dev commit" ]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse HEAD^{tree})" = "${tree_before}" ]
}

@test "a message-only amend! commit with --staged-only leaves unstaged edits out" {
  echo "edit" >>"${TEST_REPO_DIR}/README.md"
  run _run_commit "--staged-only \"amend! feat: dev commit\" --body \"feat: better subject\""
  [ "${status}" -eq 0 ]
  [ "$(git -C "${TEST_REPO_DIR}" log -1 --format=%s)" = "amend! feat: dev commit" ]
  [ -z "$(git -C "${TEST_REPO_DIR}" diff --name-only HEAD~1 HEAD)" ]
  [ -n "$(git -C "${TEST_REPO_DIR}" diff --name-only)" ]
}

@test "an empty amend! commit still needs the new message as its body" {
  run _run_commit "\"amend! feat: dev commit\""
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"amend! commit needs"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" log -1 --format=%s)" = "feat: dev commit" ]
}

# A run that selects content asked for a content change: when the selection
# ends up empty, an amend! subject must not turn it into a message-only commit.
@test "an amend! commit with --only on an unchanged path makes no commit" {
  local head
  head="$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)"
  run _run_commit "--only DEV.md \"amend! feat: dev commit\" --body \"feat: better subject\""
  [[ "${output}" == *"No changes to commit"* ]]
  [[ "${output}" != *"Message-only amend! commit"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)" = "${head}" ]
}

@test "an amend! commit whose only staged file is local-only makes no commit" {
  local head
  head="$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)"
  echo "# Claude" >"${TEST_REPO_DIR}/CLAUDE.md"
  git -C "${TEST_REPO_DIR}" add -f CLAUDE.md
  run _run_commit "--staged-only \"amend! feat: dev commit\" --body \"feat: better subject\""
  [[ "${output}" != *"Message-only amend! commit"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)" = "${head}" ]
}

@test "with nothing to commit, a fixup! or plain subject still makes no commit" {
  local head
  head="$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)"
  run _run_commit "\"fixup! feat: dev commit\""
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"No changes to commit"* ]]
  run _run_commit "\"feat: other\" --body \"feat: x\""
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"No changes to commit"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)" = "${head}" ]
}

# ── CGW_LOG_DIR ───────────────────────────────────────────────────────────────
# Each linked worktree got a logs/ folder from the wrappers. CGW_LOG_DIR in the
# main worktree's .cgw.conf (which a linked worktree falls back to) moves them.

@test "CGW_LOG_DIR from .cgw.conf keeps a linked worktree free of logs/" {
  local wt="${TEST_TMPDIR}/wt" shared="${TEST_TMPDIR}/shared-logs"
  echo "CGW_LOG_DIR=\"${shared}\"" >"${TEST_REPO_DIR}/.cgw.conf"
  git -C "${TEST_REPO_DIR}" worktree add --quiet -b feature/wt "${wt}"
  echo "wt" >"${wt}/wt.txt"
  git -C "${wt}" add wt.txt
  run bash -c "
    cd '${wt}'
    unset PROJECT_ROOT CGW_LOG_DIR
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git' CGW_LINT_CMD=ruff CGW_FORMAT_CMD='' CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/commit_enhanced.sh' --skip-lint 'feat: add wt'
  "
  [ "${status}" -eq 0 ]
  [ ! -e "${wt}/logs" ]
  compgen -G "${shared}/commit_enhanced_*.log" >/dev/null
  [ -z "$(git -C "${wt}" status --porcelain)" ]
}

@test "a CGW_LOG_DIR inside the project does not trip --strict-untracked" {
  echo "d" >"${TEST_REPO_DIR}/d.txt"
  git -C "${TEST_REPO_DIR}" add d.txt
  CGW_LOG_DIR="build-logs" run _run_commit "--skip-lint --strict-untracked \"feat: add d\""
  [ "${status}" -eq 0 ]
  compgen -G "${TEST_REPO_DIR}/build-logs/commit_enhanced_*.log" >/dev/null
}

@test "without CGW_LOG_DIR the logs still go to logs/ in the project" {
  echo "c" >"${TEST_REPO_DIR}/c.txt"
  git -C "${TEST_REPO_DIR}" add c.txt
  run _run_commit "--skip-lint \"feat: add c\""
  [ "${status}" -eq 0 ]
  compgen -G "${TEST_REPO_DIR}/logs/commit_enhanced_*.log" >/dev/null
}

# ── Local-only file protection ────────────────────────────────────────────────

@test "CLAUDE.md is never staged or committed" {
  # Create CLAUDE.md and stage everything
  echo "# Claude" > "${TEST_REPO_DIR}/CLAUDE.md"
  echo "real content" > "${TEST_REPO_DIR}/real.txt"
  git -C "${TEST_REPO_DIR}" add .
  _run_commit "--skip-lint \"feat: add real content\"" || true
  # CLAUDE.md must not appear in git tree
  tracked=$(git -C "${TEST_REPO_DIR}" ls-files CLAUDE.md)
  [ -z "${tracked}" ]
}

@test "CGW_LOCAL_FILES_EXEMPT lets a plain-file entry through (bug #4 regression)" {
  # Bug #4: _is_exempt was only consulted in the directory branch, so an exempt
  # plain-file entry (e.g. "CLAUDE.md") was still unstaged. Now it should commit.
  echo "# Claude" > "${TEST_REPO_DIR}/CLAUDE.md"
  git -C "${TEST_REPO_DIR}" add CLAUDE.md
  bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_LINT_CMD=ruff
    export CGW_FORMAT_CMD=''
    export CGW_NON_INTERACTIVE=1
    export CGW_LOCAL_FILES='CLAUDE.md'
    export CGW_LOCAL_FILES_EXEMPT='CLAUDE.md'
    bash '${CGW_PROJECT_ROOT}/scripts/git/commit_enhanced.sh' --skip-lint 'docs: add exempt CLAUDE.md'
  "
  # CLAUDE.md should now be tracked
  tracked=$(git -C "${TEST_REPO_DIR}" ls-files CLAUDE.md)
  [ -n "${tracked}" ]
}

@test "allows git rm --cached of a tracked local-only file (bug #7 regression)" {
  # Reproduce: user adds a dir to CGW_LOCAL_FILES, then does `git rm --cached` to untrack it.
  # commit_enhanced.sh was calling `git reset HEAD <file>` on every staged path that matched
  # CGW_LOCAL_FILES — including deletions — thereby silently undoing the git rm.
  # Contract (matches hooks/pre-commit --diff-filter=AM): only add/modify entries are blocked;
  # staged deletions must pass through so users can untrack files.
  echo "# Claude" > "${TEST_REPO_DIR}/CLAUDE.md"
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null add CLAUDE.md
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet -m "chore: leak CLAUDE.md"
  git -C "${TEST_REPO_DIR}" rm --cached CLAUDE.md
  run _run_commit "--skip-lint \"chore: untrack CLAUDE.md (local-only)\""
  [ "${status}" -eq 0 ]
  tracked=$(git -C "${TEST_REPO_DIR}" ls-files CLAUDE.md)
  [ -z "${tracked}" ]
  [ -f "${TEST_REPO_DIR}/CLAUDE.md" ]
}

@test "anchored matching: logs.md is not blocked when CGW_LOCAL_FILES is 'logs/' (bug #6 regression)" {
  # Bug #6: prefix match without "$" anchor blocked anything starting with the
  # entry, so "logs/" wrongly blocked logs.md. Anchored match now permits it.
  echo "# Logs" > "${TEST_REPO_DIR}/logs.md"
  git -C "${TEST_REPO_DIR}" add logs.md
  bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_LINT_CMD=ruff
    export CGW_FORMAT_CMD=''
    export CGW_NON_INTERACTIVE=1
    export CGW_LOCAL_FILES='logs/'
    bash '${CGW_PROJECT_ROOT}/scripts/git/commit_enhanced.sh' --skip-lint 'docs: add logs.md'
  "
  tracked=$(git -C "${TEST_REPO_DIR}" ls-files logs.md)
  [ -n "${tracked}" ]
}

# ── --skip-lint flag ──────────────────────────────────────────────────────────

@test "--skip-lint skips lint step" {
  echo "skip lint test" > "${TEST_REPO_DIR}/skip_test.txt"
  git -C "${TEST_REPO_DIR}" add skip_test.txt
  run _run_commit "--skip-lint \"feat: skip lint test\""
  [ "${status}" -eq 0 ]
  # ruff mock log should be empty or absent when skipped
}

# ── --staged-only flag ────────────────────────────────────────────────────────

@test "--staged-only does not auto-stage unstaged files" {
  echo "unstaged" > "${TEST_REPO_DIR}/unstaged.txt"
  # Do NOT git add — file is untracked
  run _run_commit "--skip-lint --staged-only \"feat: staged only\""
  # Unstaged file should not end up committed
  tracked=$(git -C "${TEST_REPO_DIR}" ls-files unstaged.txt)
  [ -z "${tracked}" ]
}

# ── --non-interactive flag ────────────────────────────────────────────────────

@test "--non-interactive auto-stages tracked modified files" {
  # Create a tracked file and modify it without staging
  echo "initial" > "${TEST_REPO_DIR}/tracked.txt"
  git -C "${TEST_REPO_DIR}" add tracked.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add tracked"
  echo "modified" > "${TEST_REPO_DIR}/tracked.txt"
  # Non-interactive should auto-stage the modification
  run _run_commit "--skip-lint \"feat: auto-staged change\""
  [ "${status}" -eq 0 ]
}

# ── CGW_REQUIRE_EXPLICIT_STAGING ──────────────────────────────────────────────

@test "CGW_REQUIRE_EXPLICIT_STAGING=1 refuses to auto-stage and leaves HEAD unchanged" {
  echo "initial" > "${TEST_REPO_DIR}/tracked.txt"
  git -C "${TEST_REPO_DIR}" add tracked.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add tracked"
  echo "modified" > "${TEST_REPO_DIR}/tracked.txt"
  local before
  before=$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)
  export CGW_REQUIRE_EXPLICIT_STAGING=1
  run _run_commit "--skip-lint \"feat: would auto-stage\""
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"refusing to auto-stage"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)" = "${before}" ]
  [ -z "$(git -C "${TEST_REPO_DIR}" diff --cached --name-only)" ]
}

@test "CGW_REQUIRE_EXPLICIT_STAGING=1 still commits with --all" {
  echo "initial" > "${TEST_REPO_DIR}/tracked.txt"
  git -C "${TEST_REPO_DIR}" add tracked.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add tracked"
  echo "modified" > "${TEST_REPO_DIR}/tracked.txt"
  export CGW_REQUIRE_EXPLICIT_STAGING=1
  run _run_commit "--skip-lint --all \"feat: explicit bulk commit\""
  [ "${status}" -eq 0 ]
  git -C "${TEST_REPO_DIR}" show --name-only --pretty=format: HEAD | grep -q "^tracked.txt$"
}

@test "CGW_REQUIRE_EXPLICIT_STAGING=1 still commits with --only" {
  echo "a v1" > "${TEST_REPO_DIR}/file_a.txt"
  echo "b v1" > "${TEST_REPO_DIR}/file_b.txt"
  git -C "${TEST_REPO_DIR}" add file_a.txt file_b.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add both files"
  echo "a v2" > "${TEST_REPO_DIR}/file_a.txt"
  echo "b v2" > "${TEST_REPO_DIR}/file_b.txt"
  export CGW_REQUIRE_EXPLICIT_STAGING=1
  run _run_commit "--skip-lint --only file_a.txt \"feat: only file_a\""
  [ "${status}" -eq 0 ]
  changed_files=$(git -C "${TEST_REPO_DIR}" show --name-only --pretty=format: HEAD | grep -v '^$')
  [[ "${changed_files}" == *"file_a.txt"* ]]
  [[ "${changed_files}" != *"file_b.txt"* ]]
}

@test "CGW_REQUIRE_EXPLICIT_STAGING=1 commits pre-staged files and leaves the rest" {
  echo "a v1" > "${TEST_REPO_DIR}/file_a.txt"
  echo "b v1" > "${TEST_REPO_DIR}/file_b.txt"
  git -C "${TEST_REPO_DIR}" add file_a.txt file_b.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add both files"
  echo "a v2" > "${TEST_REPO_DIR}/file_a.txt"
  echo "b v2" > "${TEST_REPO_DIR}/file_b.txt"
  git -C "${TEST_REPO_DIR}" add file_a.txt
  export CGW_REQUIRE_EXPLICIT_STAGING=1
  run _run_commit "--skip-lint \"feat: pre-staged file_a\""
  [ "${status}" -eq 0 ]
  changed_files=$(git -C "${TEST_REPO_DIR}" show --name-only --pretty=format: HEAD | grep -v '^$')
  [[ "${changed_files}" == *"file_a.txt"* ]]
  [[ "${changed_files}" != *"file_b.txt"* ]]
}

# ── Safe default: pre-staged files are respected ──────────────────────────────

@test "pre-staged files only: unstaged changes do NOT get bundled (safe default)" {
  # Setup: create two tracked files, commit them, then modify both
  echo "file_a v1" > "${TEST_REPO_DIR}/file_a.txt"
  echo "file_b v1" > "${TEST_REPO_DIR}/file_b.txt"
  git -C "${TEST_REPO_DIR}" add file_a.txt file_b.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add both files"

  echo "file_a v2" > "${TEST_REPO_DIR}/file_a.txt"  # intended change
  echo "file_b v2" > "${TEST_REPO_DIR}/file_b.txt"  # unrelated, should NOT be committed

  # Pre-stage only file_a
  git -C "${TEST_REPO_DIR}" add file_a.txt

  run _run_commit "--skip-lint \"feat: intended change to file_a\""
  [ "${status}" -eq 0 ]

  # file_a.txt in the new commit
  changed_files=$(git -C "${TEST_REPO_DIR}" show --name-only --pretty=format: HEAD | grep -v '^$')
  [[ "${changed_files}" == *"file_a.txt"* ]]
  # file_b.txt must NOT be in the commit
  [[ "${changed_files}" != *"file_b.txt"* ]]

  # file_b.txt should still be a pending working-tree change
  git -C "${TEST_REPO_DIR}" diff --name-only | grep -q "^file_b.txt$"
}

# ── --all flag: force bulk-stage ──────────────────────────────────────────────

@test "--all overrides pre-stage respect and commits everything" {
  echo "file_a v1" > "${TEST_REPO_DIR}/file_a.txt"
  echo "file_b v1" > "${TEST_REPO_DIR}/file_b.txt"
  git -C "${TEST_REPO_DIR}" add file_a.txt file_b.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add both files"

  echo "file_a v2" > "${TEST_REPO_DIR}/file_a.txt"
  echo "file_b v2" > "${TEST_REPO_DIR}/file_b.txt"

  # Pre-stage only file_a, but pass --all to override
  git -C "${TEST_REPO_DIR}" add file_a.txt

  run _run_commit "--skip-lint --all \"feat: intentional bulk commit\""
  [ "${status}" -eq 0 ]

  # Both files should be in the new commit
  changed_files=$(git -C "${TEST_REPO_DIR}" show --name-only --pretty=format: HEAD | grep -v '^$')
  [[ "${changed_files}" == *"file_a.txt"* ]]
  [[ "${changed_files}" == *"file_b.txt"* ]]
}

# ── --only flag: explicit selective staging ───────────────────────────────────

@test "--only stages only listed paths, ignoring prior index state" {
  echo "file_a v1" > "${TEST_REPO_DIR}/file_a.txt"
  echo "file_b v1" > "${TEST_REPO_DIR}/file_b.txt"
  echo "file_c v1" > "${TEST_REPO_DIR}/file_c.txt"
  git -C "${TEST_REPO_DIR}" add file_a.txt file_b.txt file_c.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add three files"

  echo "file_a v2" > "${TEST_REPO_DIR}/file_a.txt"
  echo "file_b v2" > "${TEST_REPO_DIR}/file_b.txt"
  echo "file_c v2" > "${TEST_REPO_DIR}/file_c.txt"

  # Pre-stage file_a (should get reset), then --only should pick file_b + file_c
  git -C "${TEST_REPO_DIR}" add file_a.txt

  run _run_commit "--skip-lint --only file_b.txt --only file_c.txt \"feat: only b and c\""
  [ "${status}" -eq 0 ]

  changed_files=$(git -C "${TEST_REPO_DIR}" show --name-only --pretty=format: HEAD | grep -v '^$')
  [[ "${changed_files}" != *"file_a.txt"* ]]
  [[ "${changed_files}" == *"file_b.txt"* ]]
  [[ "${changed_files}" == *"file_c.txt"* ]]

  # file_a should still be a pending working-tree change
  git -C "${TEST_REPO_DIR}" diff --name-only | grep -q "^file_a.txt$"
}

@test "--only rejects missing pathspec argument" {
  run _run_commit "--only --skip-lint \"feat: bad usage\""
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"--only requires a pathspec"* ]]
}

@test "--only stages a tracked file that later became gitignored" {
  # Track the file first, commit, THEN gitignore its directory.
  mkdir -p "${TEST_REPO_DIR}/docs"
  echo "note v1" > "${TEST_REPO_DIR}/docs/note.md"
  git -C "${TEST_REPO_DIR}" add docs/note.md
  git -C "${TEST_REPO_DIR}" commit -q -m "chore: add note"
  echo "docs/" > "${TEST_REPO_DIR}/.gitignore"
  echo "note v2" > "${TEST_REPO_DIR}/docs/note.md"

  run _run_commit "--skip-lint --only docs/note.md \"docs: update note\""
  [ "${status}" -eq 0 ]
  # The updated content is actually in the new commit.
  run git -C "${TEST_REPO_DIR}" show HEAD:docs/note.md
  [[ "${output}" == *"note v2"* ]]
}

@test "--only <dir> does not force-add ignored untracked files alongside a tracked one" {
  mkdir -p "${TEST_REPO_DIR}/docs"
  echo "note v1" > "${TEST_REPO_DIR}/docs/note.md"
  git -C "${TEST_REPO_DIR}" add docs/note.md
  git -C "${TEST_REPO_DIR}" commit -q -m "chore: add note"
  echo "docs/" > "${TEST_REPO_DIR}/.gitignore"      # dir ignored AFTER note.md tracked
  echo "note v2" > "${TEST_REPO_DIR}/docs/note.md"
  echo "junk"   > "${TEST_REPO_DIR}/docs/artifact.log"  # ignored + untracked

  run _run_commit "--skip-lint --only docs/ \"docs: update note\""
  [ "${status}" -eq 0 ]
  run git -C "${TEST_REPO_DIR}" show HEAD:docs/note.md
  [[ "${output}" == *"note v2"* ]]
  run git -C "${TEST_REPO_DIR}" ls-tree -r --name-only HEAD
  [[ "${output}" != *"docs/artifact.log"* ]]   # ensure ignored, untracked artifacts aren't staged
}

@test "--only surfaces git's error text when staging genuinely fails" {
  run _run_commit "--skip-lint --only does-not-exist.txt \"feat: nope\""
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Failed to stage: does-not-exist.txt"* ]]   # generic message kept
  [[ "${output}" == *"did not match"* ]]                          # git's actionable text now surfaced
}

# ── Lint failure / auto-fix ───────────────────────────────────────────────────

@test "lint failure in NI mode exits 1 when errors remain after auto-fix" {
  install_mock_lint_with_errors
  # Must be .py: the gate scopes to staged files matching CGW_LINT_EXTENSIONS
  echo "bad python" > "${TEST_REPO_DIR}/lint_test.py"
  git -C "${TEST_REPO_DIR}" add lint_test.py
  run _run_commit "\"feat: lint failure test\""
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"quality"* ]] || [[ "${output}" == *"lint"* ]] || \
    [[ "${output}" == *"error"* ]]
}

@test "lint auto-fix succeeds: exits 0 and creates commit" {
  install_mock_lint_fixable
  echo "fixable content" > "${TEST_REPO_DIR}/fixable.py"
  git -C "${TEST_REPO_DIR}" add fixable.py
  run _run_commit "\"feat: auto-fix succeeds\""
  [ "${status}" -eq 0 ]
  last_msg=$(git -C "${TEST_REPO_DIR}" log -1 --format="%s")
  [ "${last_msg}" = "feat: auto-fix succeeds" ]
}

# ── Format check ──────────────────────────────────────────────────────────────

@test "format check failure surfaces FORMAT ERRORS message" {
  install_mock_format_with_errors
  echo "unformatted" > "${TEST_REPO_DIR}/fmt_test.py"
  git -C "${TEST_REPO_DIR}" add fmt_test.py
  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_LINT_CMD=''
    export CGW_FORMAT_CMD='ruff'
    export CGW_FORMAT_CHECK_ARGS='format --check'
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/commit_enhanced.sh' 'feat: format test'
  "
  [[ "${output}" == *"FORMAT ERRORS"* ]] || [[ "${output}" == *"would reformat"* ]]
}

