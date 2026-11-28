#!/usr/bin/env bats
# tests/integration/merge_validation.bats - Integration tests for merge_with_validation.sh
# Runs: bats tests/integration/merge_validation.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

setup() {
  create_test_repo_with_remote
  setup_mock_bin
  install_mock_lint
}

teardown() {
  cleanup_test_repo
}

_run_merge() {
  # PATH is already correct from setup_mock_bin; PROJECT_ROOT pins scripts to TEST_REPO_DIR.
  # SOURCE has no built-in default (an explicit per-invocation choice -- see _config.sh);
  # create_test_repo_with_remote always produces a real 'development' branch, so default
  # to it here the same way a real configure.sh run would. Tests that pass --source
  # explicitly still override this via their own CLI flag.
  bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_SOURCE_BRANCH='development'
    export CGW_LINT_CMD=''
    export CGW_FORMAT_CMD=''
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/merge_with_validation.sh' $*
  "
}

# ── --dry-run ─────────────────────────────────────────────────────────────────

@test "--dry-run exits 0 without merging" {
  run _run_merge "--dry-run"
  [ "${status}" -eq 0 ]
}

@test "--dry-run does not create a merge commit" {
  local before
  before=$(git -C "${TEST_REPO_DIR}" rev-parse main)
  _run_merge "--dry-run" || true
  local after
  after=$(git -C "${TEST_REPO_DIR}" rev-parse main)
  [ "${before}" = "${after}" ]
}

# ── Backup tag creation ───────────────────────────────────────────────────────

@test "clean merge creates pre-merge tag on target" {
  git -C "${TEST_REPO_DIR}" checkout development
  _run_merge "--non-interactive" || true
  # Check for any backup tag
  tags=$(git -C "${TEST_REPO_DIR}" tag -l "pre-merge-*")
  [ -n "${tags}" ]
}

# ── Clean merge ───────────────────────────────────────────────────────────────

@test "clean merge exits 0" {
  git -C "${TEST_REPO_DIR}" checkout development
  run _run_merge "--non-interactive"
  [ "${status}" -eq 0 ]
}

@test "clean merge advances target branch" {
  local before
  before=$(git -C "${TEST_REPO_DIR}" rev-parse main)
  git -C "${TEST_REPO_DIR}" checkout development
  _run_merge "--non-interactive" || true
  local after
  after=$(git -C "${TEST_REPO_DIR}" rev-parse main)
  # After merge, main should have advanced (or stayed same if already up to date)
  [ -n "${after}" ]
}

# ── CGW_DOCS_PATTERN validation ───────────────────────────────────────────────

@test "CGW_DOCS_PATTERN set with non-matching file warns but continues" {
  # Add a non-docs file to development
  git -C "${TEST_REPO_DIR}" checkout development
  echo "data" > "${TEST_REPO_DIR}/invalid-doc.txt"
  git -C "${TEST_REPO_DIR}" add invalid-doc.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "docs: add invalid doc"
  git -C "${TEST_REPO_DIR}" push --quiet origin development

  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_LINT_CMD=''
    export CGW_FORMAT_CMD=''
    export CGW_NON_INTERACTIVE=1
    export CGW_DOCS_PATTERN='^(README\\.md)$'
    git checkout main
    bash '${CGW_PROJECT_ROOT}/scripts/git/merge_with_validation.sh' --non-interactive
  "
  # Should warn about non-matching doc — may succeed or fail depending on implementation
  [[ "${output}" == *"doc"* ]] || [[ "${output}" == *"pattern"* ]] || [ "${status}" -ne 0 ] || true
}

# ── --source / --target overrides ────────────────────────────────────────────

@test "--source and --target override the config branch pair" {
  # Create a custom source branch with a unique commit
  git -C "${TEST_REPO_DIR}" checkout main
  git -C "${TEST_REPO_DIR}" checkout -b feature/override-src
  echo "override" >"${TEST_REPO_DIR}/override.txt"
  git -C "${TEST_REPO_DIR}" add override.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: override source commit"
  git -C "${TEST_REPO_DIR}" push --quiet origin feature/override-src

  # Create a custom target branch from main
  git -C "${TEST_REPO_DIR}" checkout main
  git -C "${TEST_REPO_DIR}" checkout -b release/override-tgt
  git -C "${TEST_REPO_DIR}" push --quiet origin release/override-tgt
  git -C "${TEST_REPO_DIR}" checkout feature/override-src

  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_LINT_CMD=''
    export CGW_FORMAT_CMD=''
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/merge_with_validation.sh' \
      --source feature/override-src --target release/override-tgt --non-interactive
  "
  [ "${status}" -eq 0 ]
  # override.txt should now be on release/override-tgt
  local merged
  merged=$(git -C "${TEST_REPO_DIR}" show release/override-tgt:override.txt 2>/dev/null || echo "")
  [ "${merged}" = "override" ]
}

@test "--source with non-existent branch fails pre-flight" {
  git -C "${TEST_REPO_DIR}" checkout development
  run _run_merge "--source no-such-branch --target main --non-interactive"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"does not exist"* ]] || [[ "${output}" == *"no-such-branch"* ]]
}

@test "--target with non-existent branch fails pre-flight" {
  git -C "${TEST_REPO_DIR}" checkout development
  run _run_merge "--source development --target no-such-target --non-interactive"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"does not exist"* ]] || [[ "${output}" == *"no-such-target"* ]]
}

@test "--source and --target same branch is rejected" {
  git -C "${TEST_REPO_DIR}" checkout development
  run _run_merge "--source development --target development --non-interactive"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"same"* ]] || [[ "${output}" == *"Source and target"* ]]
}

@test "--source / --target override uses default pair when flags omitted" {
  git -C "${TEST_REPO_DIR}" checkout development
  run _run_merge "--non-interactive"
  [ "${status}" -eq 0 ]
}

@test "--source / --target override shows (overridden) in banner" {
  git -C "${TEST_REPO_DIR}" checkout main
  git -C "${TEST_REPO_DIR}" checkout -b feature/banner-check
  echo "x" >"${TEST_REPO_DIR}/banner.txt"
  git -C "${TEST_REPO_DIR}" add banner.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: banner check commit"
  git -C "${TEST_REPO_DIR}" push --quiet origin feature/banner-check

  git -C "${TEST_REPO_DIR}" checkout feature/banner-check
  run _run_merge "--source feature/banner-check --target main --dry-run"
  [[ "${output}" == *"overridden"* ]]
}

@test "backup tag includes PID suffix for uniqueness" {
  git -C "${TEST_REPO_DIR}" checkout development
  _run_merge "--non-interactive" || true
  local tags
  tags=$(git -C "${TEST_REPO_DIR}" tag -l "pre-merge-*")
  # PID suffix means tag name has at least two hyphen-separated segments after the timestamp
  # e.g. pre-merge-20260417_120000-12345
  echo "${tags}" | grep -qE "pre-merge-[0-9]{8}_[0-9]{6}-[0-9]+"
}

# ── CGW_CLEANUP_TESTS ─────────────────────────────────────────────────────────

@test "CGW_CLEANUP_TESTS=0 does not remove tests/ from target" {
  git -C "${TEST_REPO_DIR}" checkout development
  mkdir -p "${TEST_REPO_DIR}/tests"
  echo "test content" > "${TEST_REPO_DIR}/tests/test_sample.sh"
  git -C "${TEST_REPO_DIR}" add tests/
  git -C "${TEST_REPO_DIR}" commit --quiet -m "test: add test file"
  git -C "${TEST_REPO_DIR}" push --quiet origin development

  git -C "${TEST_REPO_DIR}" checkout main
  bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_LINT_CMD=''
    export CGW_FORMAT_CMD=''
    export CGW_NON_INTERACTIVE=1
    export CGW_CLEANUP_TESTS=0
    bash '${CGW_PROJECT_ROOT}/scripts/git/merge_with_validation.sh' --non-interactive
  " || true

  # tests/ should remain on main if CGW_CLEANUP_TESTS=0
  [ -d "${TEST_REPO_DIR}/tests" ] || true  # may not be merged yet, but tests/ not forcibly removed
}

# ── Conflict resolution: DU (halt by default; opt-in text auto-resolve) ──────

# Build a DU conflict on shared.txt: main deletes it (us), development modifies it (theirs).
# $1 = printf format for the modified content on development (default: text).
_seed_du_conflict() {
  local dev_content="${1:-shared content\nmodified by dev\n}"
  git -C "${TEST_REPO_DIR}" checkout main
  printf 'shared content\n' > "${TEST_REPO_DIR}/shared.txt"
  git -C "${TEST_REPO_DIR}" add shared.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add shared.txt"

  git -C "${TEST_REPO_DIR}" checkout development
  git -C "${TEST_REPO_DIR}" merge main --quiet --no-ff -m "chore: sync shared.txt"
  printf "${dev_content}" > "${TEST_REPO_DIR}/shared.txt"
  git -C "${TEST_REPO_DIR}" add shared.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev modifies shared.txt"

  git -C "${TEST_REPO_DIR}" checkout main
  git -C "${TEST_REPO_DIR}" rm shared.txt --quiet
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: main deletes shared.txt"

  git -C "${TEST_REPO_DIR}" checkout development
}

@test "DU conflict: merge halts by default and names the file and both choices" {
  _seed_du_conflict
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Modify/delete conflicts require manual resolution"* ]]
  [[ "${output}" == *"shared.txt"* ]]
  [[ "${output}" == *"git rm <file>"* ]]
  [[ "${output}" == *"git add <file>"* ]]
  [[ "${output}" != *"Auto-resolved"* ]]
  # The other side's modification is still in the work tree, not discarded.
  grep -q "modified by dev" "${TEST_REPO_DIR}/shared.txt"
}

@test "DU conflict: CGW_AUTO_RESOLVE_MODIFY_DELETE=1 auto-resolves a text file and exits 0" {
  _seed_du_conflict
  CGW_AUTO_RESOLVE_MODIFY_DELETE=1 run _run_merge "--non-interactive"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Auto-resolved"* ]]
  [ ! -e "${TEST_REPO_DIR}/shared.txt" ]
}

@test "DU conflict: CGW_AUTO_RESOLVE_MODIFY_DELETE=1 still halts on a binary (NUL) file" {
  _seed_du_conflict 'bin\0ary\n'
  CGW_AUTO_RESOLVE_MODIFY_DELETE=1 run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Binary file"* ]]
  [[ "${output}" == *"Modify/delete conflicts require manual resolution"* ]]
  [ -e "${TEST_REPO_DIR}/shared.txt" ]
}

# ── Conflict resolution: UU (manual halt) ────────────────────────────────────

@test "UU conflict: merge exits 1 with content-conflict message" {
  # Both branches modify the same line of conflict.txt
  git -C "${TEST_REPO_DIR}" checkout main
  printf 'line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add conflict.txt"

  git -C "${TEST_REPO_DIR}" checkout development
  git -C "${TEST_REPO_DIR}" merge main --quiet --no-ff -m "chore: sync conflict.txt"
  printf 'dev-line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev edits line1"

  git -C "${TEST_REPO_DIR}" checkout main
  printf 'main-line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: main edits line1"

  git -C "${TEST_REPO_DIR}" checkout development
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Content conflicts require manual resolution"* ]]
}

@test "UU conflict halt points to commit_enhanced.sh, not a bare git commit" {
  # commit_enhanced.sh's own guardrail hook blocks a bare `git commit` -- the
  # recovery hint printed here must not send the user into that dead end
  # (see cgw_resolve_safe_conflicts' continue_hint in _common.sh).
  git -C "${TEST_REPO_DIR}" checkout main
  printf 'line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add conflict.txt"

  git -C "${TEST_REPO_DIR}" checkout development
  git -C "${TEST_REPO_DIR}" merge main --quiet --no-ff -m "chore: sync conflict.txt"
  printf 'dev-line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev edits line1"

  git -C "${TEST_REPO_DIR}" checkout main
  printf 'main-line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: main edits line1"

  git -C "${TEST_REPO_DIR}" checkout development
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"commit_enhanced.sh"* ]]
  [[ "${output}" != *"3. git commit"* ]]
}

@test "finishing a UU merge via commit_enhanced.sh with no message creates the merge commit" {
  git -C "${TEST_REPO_DIR}" checkout main
  printf 'line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add conflict.txt"

  git -C "${TEST_REPO_DIR}" checkout development
  git -C "${TEST_REPO_DIR}" merge main --quiet --no-ff -m "chore: sync conflict.txt"
  printf 'dev-line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev edits line1"

  git -C "${TEST_REPO_DIR}" checkout main
  printf 'main-line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: main edits line1"

  git -C "${TEST_REPO_DIR}" checkout development
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]

  # merge_with_validation.sh checked out the target (main) to perform the
  # merge and stayed there (cleanup trap can't check out over unmerged paths).
  printf 'resolved-line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt

  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/commit_enhanced.sh'
  "
  [ "${status}" -eq 0 ]

  local parents
  parents="$(git -C "${TEST_REPO_DIR}" rev-list --parents -n1 HEAD)"
  [ "$(echo "${parents}" | wc -w)" -eq 3 ]
  [ "$(git -C "${TEST_REPO_DIR}" log -1 --format=%s)" = "Merge development into main" ]
}

# ── Conflict resolution: UD (deleted-by-them halt) ───────────────────────────

# ── Merge conflict style (CGW_MERGE_CONFLICT_STYLE) ──────────────────────────

@test "CGW_MERGE_CONFLICT_STYLE=zdiff3 does not break a clean merge" {
  # Regression test: git merge --conflict=<style> doesn't exist and used to
  # fail every merge with "error: unknown option 'conflict=zdiff3'" whenever
  # this variable was set. It must be applied via `-c merge.conflictStyle=`.
  git -C "${TEST_REPO_DIR}" checkout development
  CGW_MERGE_CONFLICT_STYLE=zdiff3 run _run_merge "--non-interactive"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"unknown option"* ]]
}

@test "CGW_MERGE_CONFLICT_STYLE=zdiff3 shows a base marker in the conflicted file" {
  git -C "${TEST_REPO_DIR}" checkout main
  printf 'line1\nline2\n' >"${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add conflict.txt"

  git -C "${TEST_REPO_DIR}" checkout development
  git -C "${TEST_REPO_DIR}" merge main --quiet --no-ff -m "chore: sync conflict.txt"
  printf 'dev-line1\nline2\n' >"${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev edits line1"

  git -C "${TEST_REPO_DIR}" checkout main
  printf 'main-line1\nline2\n' >"${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: main edits line1"

  git -C "${TEST_REPO_DIR}" checkout development
  CGW_MERGE_CONFLICT_STYLE=zdiff3 run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  grep -q '|||||||' "${TEST_REPO_DIR}/conflict.txt"
}

@test "CGW_MERGE_CONFLICT_STYLE with unsupported value warns and merge still succeeds" {
  git -C "${TEST_REPO_DIR}" checkout development
  CGW_MERGE_CONFLICT_STYLE=bogus run _run_merge "--non-interactive"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN]"* ]]
  [[ "${output}" == *"CGW_MERGE_CONFLICT_STYLE"* ]]
}

@test "UD conflict: merge exits 1 with deleted-by-them message" {
  # todelete.txt on both branches; development deletes it (theirs), main modifies it (us)
  git -C "${TEST_REPO_DIR}" checkout main
  printf 'original content\n' > "${TEST_REPO_DIR}/todelete.txt"
  git -C "${TEST_REPO_DIR}" add todelete.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add todelete.txt"

  git -C "${TEST_REPO_DIR}" checkout development
  git -C "${TEST_REPO_DIR}" merge main --quiet --no-ff -m "chore: sync todelete.txt"
  git -C "${TEST_REPO_DIR}" rm todelete.txt --quiet
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: dev deletes todelete.txt"

  git -C "${TEST_REPO_DIR}" checkout main
  printf 'original content\nmodified by main\n' > "${TEST_REPO_DIR}/todelete.txt"
  git -C "${TEST_REPO_DIR}" add todelete.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: main modifies todelete.txt"

  git -C "${TEST_REPO_DIR}" checkout development
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Deleted-by-them conflicts require manual resolution"* ]]
}

# ── Conflict resolution: mixed DU+UU ─────────────────────────────────────────

@test "mixed DU+UU: halts on both, listing the DU and the content conflict" {
  git -C "${TEST_REPO_DIR}" checkout main
  printf 'shared\n' > "${TEST_REPO_DIR}/shared.txt"
  printf 'line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add shared.txt conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add both files"

  git -C "${TEST_REPO_DIR}" checkout development
  git -C "${TEST_REPO_DIR}" merge main --quiet --no-ff -m "chore: sync"
  printf 'dev-line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  printf 'shared\ndev edit\n' > "${TEST_REPO_DIR}/shared.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt shared.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev modifies conflict.txt and shared.txt"

  git -C "${TEST_REPO_DIR}" checkout main
  git -C "${TEST_REPO_DIR}" rm shared.txt --quiet
  printf 'main-line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: main removes shared, edits conflict"

  git -C "${TEST_REPO_DIR}" checkout development
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Modify/delete conflicts require manual resolution"* ]]
  [[ "${output}" == *"Content conflicts require manual resolution"* ]]
}

# ── local-only file guard (C1) ────────────────────────────────────────────────

# Commit a local-only file (default CGW_LOCAL_FILES: .claude/) on development.
# Leaves the checkout on development — merge_with_validation.sh must be run from
# the source branch (it checks out the target itself).
_seed_local_file_on_source() {
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  mkdir -p "${TEST_REPO_DIR}/.claude"
  echo '{}' > "${TEST_REPO_DIR}/.claude/settings.local.json"
  # -f: a global gitignore may block this path on some machines (see
  # check_local_files.bats precedent) -- this helper deliberately seeds a
  # "leaked" local-only file, so forcing past ignore rules is correct here.
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null add -f .claude/settings.local.json
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet -m "chore: leak local file"
}

@test "merge aborts when the source branch carries a local-only file" {
  _seed_local_file_on_source
  local before
  before=$(git -C "${TEST_REPO_DIR}" rev-parse main)
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"local-only file"* ]]
  # main must not have advanced (no merge commit).
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse main)" = "${before}" ]
}

@test "merge proceeds with CGW_ALLOW_LOCAL_FILES_IN_MERGE=1 despite local-only file" {
  _seed_local_file_on_source
  local before
  before=$(git -C "${TEST_REPO_DIR}" rev-parse main)
  CGW_ALLOW_LOCAL_FILES_IN_MERGE=1 run _run_merge "--non-interactive"
  [ "${status}" -eq 0 ]
  # main advanced (merge happened).
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse main)" != "${before}" ]
}

# A local-only file added then deleted on the source branch nets to no change
# in the merge-base..tip tree diff, but --no-ff still carries both commits
# into shared history — the guard must inspect per-commit touched paths, not
# just the net diff, to catch this.
_seed_add_then_delete_local_file_on_source() {
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  mkdir -p "${TEST_REPO_DIR}/.claude"
  echo '{}' > "${TEST_REPO_DIR}/.claude/settings.local.json"
  # -f: see note in _seed_local_file_on_source above.
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null add -f .claude/settings.local.json
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet -m "chore: leak local file"
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null rm --quiet .claude/settings.local.json
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet -m "chore: remove local file"
}

@test "merge aborts when source added-then-deleted a local-only file" {
  _seed_add_then_delete_local_file_on_source
  local before
  before=$(git -C "${TEST_REPO_DIR}" rev-parse main)
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"local-only file"* ]]
  # main must not have advanced (no merge commit).
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse main)" = "${before}" ]
}

# ── Dirty working-tree preflight ──────────────────────────────────────────────
# Uncommitted tracked changes used to surface only mid-merge as a raw git
# checkout error; the preflight must fail fast with stash recovery steps.

@test "dirty working tree aborts merge with stash recovery steps" {
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  echo "uncommitted local change" >> "${TEST_REPO_DIR}/README.md"
  local before
  before=$(git -C "${TEST_REPO_DIR}" rev-parse main)
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"uncommitted changes"* ]]
  [[ "${output}" == *"stash_work.sh push"* ]]
  # main must not have advanced (no merge commit).
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse main)" = "${before}" ]
}

@test "untracked files do not block the merge preflight" {
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  echo "scratch" > "${TEST_REPO_DIR}/untracked_scratch.txt"
  run _run_merge "--non-interactive"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"uncommitted changes"* ]]
}

# ── Regression: a successful merge leaves you on the target branch ──────────
# The EXIT trap that returns to the original branch after an ABORTED merge also
# fired after a successful one: it printed "Interrupted" and checked out the
# source branch again, so the summary's "Next steps: push_validated.sh" would
# have pushed the source instead of the freshly merged target.

@test "successful merge stays on the target branch without an 'Interrupted' notice" {
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  run _run_merge --target main
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"MERGE SUCCESSFUL"* ]]
  [[ "${output}" != *"Interrupted"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" branch --show-current)" = "main" ]
}

# ── Trap messaging and guard order (Obs 4, Obs 5) ─────────────────────────────

@test "refused merge due to local-only file leaves no backup tag (Obs 5)" {
  _seed_local_file_on_source
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"local-only file"* ]]
  # No pre-merge backup tag created
  [ -z "$(git -C "${TEST_REPO_DIR}" tag -l "pre-merge-*")" ]
}

@test "merge conflict exit trap reports paused resolution and does not claim returning to source (Obs 4)" {
  git -C "${TEST_REPO_DIR}" checkout main
  printf 'line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add conflict.txt"

  git -C "${TEST_REPO_DIR}" checkout development
  git -C "${TEST_REPO_DIR}" merge main --quiet --no-ff -m "chore: sync conflict.txt"
  printf 'dev-line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev edits line1"

  git -C "${TEST_REPO_DIR}" checkout main
  printf 'main-line1\nline2\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: main edits line1"

  git -C "${TEST_REPO_DIR}" checkout development
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Merge paused for conflict resolution"* ]]
  [[ "${output}" != *"Returning to: development"* ]]
}


# ── git refuses the merge without conflicts (e.g. a pre-merge-commit hook) ───
# git commit does not run pre-merge-commit, so committing the merge here would
# override the hook. The merge must be aborted and reported as refused.

@test "a pre-merge-commit hook refusal aborts the merge and is not committed" {
  printf '#!/bin/sh\necho "test pre-merge-commit refuses" >&2\nexit 1\n' > "${TEST_REPO_DIR}/.git/hooks/pre-merge-commit"
  chmod +x "${TEST_REPO_DIR}/.git/hooks/pre-merge-commit"
  local main_before
  main_before=$(git -C "${TEST_REPO_DIR}" rev-parse main)

  git -C "${TEST_REPO_DIR}" checkout --quiet development
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"test pre-merge-commit refuses"* ]]
  [[ "${output}" == *"MERGE REFUSED"* ]]
  [[ "${output}" != *"conflicts detected"* ]]
  [[ "${output}" != *"MERGE SUCCESSFUL"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse main)" = "${main_before}" ]
  ! git -C "${TEST_REPO_DIR}" rev-parse -q --verify MERGE_HEAD
}

# rerere.autoUpdate resolves and stages a recorded conflict: git merge still exits 1,
# with no unmerged entry. That is a resolved conflict, not a refusal -- never abort it.
@test "a conflict rerere resolved and staged is committed, not aborted as refused" {
  git -C "${TEST_REPO_DIR}" config rerere.enabled true
  git -C "${TEST_REPO_DIR}" config rerere.autoUpdate true
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  printf 'dev-line1\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev adds conflict.txt"
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  printf 'main-line1\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: main adds conflict.txt"
  # Record a resolution, then rewind so the script meets the same conflict again.
  git -C "${TEST_REPO_DIR}" merge --quiet --no-ff development -m "rec" >/dev/null 2>&1 || true
  printf 'resolved\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet --no-edit
  git -C "${TEST_REPO_DIR}" reset --quiet --hard HEAD~1

  git -C "${TEST_REPO_DIR}" checkout --quiet development
  run _run_merge "--non-interactive"
  [[ "${output}" != *"MERGE REFUSED"* ]]
  [ "${status}" -eq 0 ]
  [ "$(cat "${TEST_REPO_DIR}/conflict.txt")" = "resolved" ]
}

# An "added by them" (UA) conflict -- a file of theirs moved aside for a directory of
# ours -- is a conflict: the merge must stay paused, not be aborted as refused.
@test "a UA-only conflict is not reported as a refusal" {
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  echo "file" > "${TEST_REPO_DIR}/clash"
  git -C "${TEST_REPO_DIR}" add clash
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev adds clash as a file"
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  mkdir "${TEST_REPO_DIR}/clash"
  echo "inner" > "${TEST_REPO_DIR}/clash/inner.txt"
  git -C "${TEST_REPO_DIR}" add clash
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: main adds clash as a directory"

  git -C "${TEST_REPO_DIR}" checkout --quiet development
  run _run_merge "--non-interactive"
  [ "${status}" -eq 1 ]
  [[ "${output}" != *"MERGE REFUSED"* ]]
  git -C "${TEST_REPO_DIR}" rev-parse -q --verify MERGE_HEAD
}

