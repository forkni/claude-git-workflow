#!/usr/bin/env bats
# tests/integration/push_validated.bats - Integration tests for push_validated.sh
# Runs: bats tests/integration/push_validated.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

setup() {
  create_test_repo_with_remote
  setup_mock_bin
  install_mock_lint
  git -C "${TEST_REPO_DIR}" checkout development
}

teardown() {
  cleanup_test_repo
}

_run_push() {
  # PATH is already correct from setup_mock_bin; PROJECT_ROOT pins scripts to TEST_REPO_DIR.
  bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_LINT_CMD=ruff
    export CGW_FORMAT_CMD=''
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/push_validated.sh' $*
  "
}

# ── --dry-run ─────────────────────────────────────────────────────────────────

@test "--dry-run exits 0 without pushing" {
  run _run_push "--dry-run --skip-lint"
  [ "${status}" -eq 0 ]
}

@test "--dry-run output mentions dry run" {
  run _run_push "--dry-run --skip-lint"
  [[ "${output}" == *"dry"* ]] || [[ "${output}" == *"DRY"* ]] || [[ "${output}" == *"preview"* ]]
}

@test "--dry-run does not advance remote ref" {
  # Add a commit before dry-run
  echo "new" > "${TEST_REPO_DIR}/new.txt"
  git -C "${TEST_REPO_DIR}" add new.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: new file"
  local before_remote
  before_remote=$(git -C "${TEST_REPO_DIR}" ls-remote origin refs/heads/development | cut -f1)

  _run_push "--dry-run --skip-lint" || true

  local after_remote
  after_remote=$(git -C "${TEST_REPO_DIR}" ls-remote origin refs/heads/development | cut -f1)
  [ "${before_remote}" = "${after_remote}" ]
}

# ── --skip-lint passthrough ───────────────────────────────────────────────────

@test "--skip-lint exits 0 without calling ruff" {
  run _run_push "--skip-lint --dry-run"
  [ "${status}" -eq 0 ]
  # ruff mock log should not exist or be empty
  if [ -f "${MOCK_BIN_DIR}/ruff.log" ]; then
    [ ! -s "${MOCK_BIN_DIR}/ruff.log" ]
  fi
}

# ── --skip-md-lint passthrough ────────────────────────────────────────────────

@test "--skip-md-lint is accepted and exits 0 in dry-run" {
  run _run_push "--skip-lint --skip-md-lint --dry-run"
  [ "${status}" -eq 0 ]
}

@test "--no-venv is accepted and exits 0 in dry-run" {
  run _run_push "--no-venv --skip-lint --dry-run"
  [ "${status}" -eq 0 ]
}

# ── --skip-typecheck passthrough / typecheck gate wiring ──────────────────────

@test "--skip-typecheck is accepted and exits 0 in dry-run" {
  run _run_push "--skip-lint --skip-typecheck --dry-run"
  [ "${status}" -eq 0 ]
}

@test "typecheck-only project (no lint/format/markdown) still runs the pre-push check and blocks on type errors" {
  MOCK_TYPECHECK_EXIT=1 install_mock_typecheck
  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_LINT_CMD=''
    export CGW_FORMAT_CMD=''
    export CGW_MARKDOWNLINT_CMD=''
    export CGW_TYPECHECK_CMD=mock-typecheck
    export CGW_TYPECHECK_CHECK_ARGS=''
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/push_validated.sh'
  "
  # Without CGW_TYPECHECK_CMD reaching the ':233' concatenation, the whole
  # pre-push lint block would be skipped (no CGW_LINT_CMD/FORMAT/MARKDOWNLINT)
  # and this push would succeed. It must instead abort on the type error.
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Lint check failed"* ]] || [[ "${output}" == *"Typecheck"* ]]
}

@test "typecheck-only project with --skip-typecheck pushes successfully despite type errors" {
  MOCK_TYPECHECK_EXIT=1 install_mock_typecheck
  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_LINT_CMD=''
    export CGW_FORMAT_CMD=''
    export CGW_MARKDOWNLINT_CMD=''
    export CGW_TYPECHECK_CMD=mock-typecheck
    export CGW_TYPECHECK_CHECK_ARGS=''
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/push_validated.sh' --skip-typecheck
  "
  [ "${status}" -eq 0 ]
}

# ── Protected branch force-push protection ────────────────────────────────────

@test "force-push to protected main branch aborts in non-interactive" {
  git -C "${TEST_REPO_DIR}" checkout main
  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_LINT_CMD=''
    export CGW_FORMAT_CMD=''
    export CGW_NON_INTERACTIVE=1
    export CGW_PROTECTED_BRANCHES=main
    bash '${CGW_PROJECT_ROOT}/scripts/git/push_validated.sh' --force --skip-lint
  "
  [ "${status}" -ne 0 ]
}

# ── --branch: push a non-checked-out branch ───────────────────────────────────

@test "--branch main from development: no false 'behind' abort and remote advances" {
  # Reproduce the bug precisely: push_validated.sh used HEAD (= development here)
  # instead of target_branch (= main) for the behind-remote check.  The bug fires
  # only when origin/main has commits NOT reachable from HEAD/development, which is
  # realistic in a merge-based workflow where merge commits land on main but not
  # on development.
  #
  # Setup:
  #   1. Push a commit to origin/main via main (origin/main gains commit A).
  #   2. Make another commit on local main (commit B, not yet pushed).
  #   3. Stay on development (which knows nothing of A or B).
  #
  # With the bug: cgw_rev_count HEAD origin/main = 1 (commit A) → "1 behind" → abort.
  # After fix:   cgw_rev_count main origin/main = 0              → no warning → push B.

  # Step 1 – advance origin/main with a commit development never sees.
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  echo "origin-only" >"${TEST_REPO_DIR}/origin_advance.txt"
  git -C "${TEST_REPO_DIR}" add origin_advance.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: advance origin/main only"
  git -C "${TEST_REPO_DIR}" push --quiet origin main   # origin/main now has commit A

  # Step 2 – add another local commit on main that needs pushing (commit B).
  echo "local-ahead" >"${TEST_REPO_DIR}/local_ahead.txt"
  git -C "${TEST_REPO_DIR}" add local_ahead.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: commit to push via --branch flag"
  local expected_sha
  expected_sha=$(git -C "${TEST_REPO_DIR}" rev-parse main)

  # Step 3 – return to development; HEAD now diverges from origin/main.
  git -C "${TEST_REPO_DIR}" checkout --quiet development

  # Sanity: origin/main has 1 commit (A) that development cannot reach.
  local stale_count
  stale_count=$(git -C "${TEST_REPO_DIR}" rev-list --count development..origin/main)
  [ "${stale_count}" -ge 1 ]   # precondition: bug would have triggered here

  local before_remote
  before_remote=$(git -C "${TEST_REPO_DIR}" ls-remote origin refs/heads/main | cut -f1)

  run _run_push "--branch main --skip-lint"

  # Must not abort: fixed code measures main vs origin/main, not HEAD vs origin/main.
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"behind"* ]]

  # origin/main must have advanced to commit B.
  local after_remote
  after_remote=$(git -C "${TEST_REPO_DIR}" ls-remote origin refs/heads/main | cut -f1)
  [ "${after_remote}" = "${expected_sha}" ]
  [ "${before_remote}" != "${after_remote}" ]
}

@test "--branch main from development: ahead count reflects main, not development" {
  # Companion: the "commits to be pushed" display must count main's commits over
  # origin/main, not HEAD/development's divergence from origin/main.
  #
  # Same setup: advance origin/main once (commit A), then add one more local commit
  # on main (commit B).  After fix, "ahead = 1" (only B); before fix it would show
  # the divergence of development from origin/main (which may be 0 or wrong).

  git -C "${TEST_REPO_DIR}" checkout --quiet main
  echo "origin-only-2" >"${TEST_REPO_DIR}/origin_advance2.txt"
  git -C "${TEST_REPO_DIR}" add origin_advance2.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: advance origin/main for ahead-count test"
  git -C "${TEST_REPO_DIR}" push --quiet origin main   # origin/main gains commit A

  echo "local-ahead-2" >"${TEST_REPO_DIR}/local_ahead2.txt"
  git -C "${TEST_REPO_DIR}" add local_ahead2.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: ahead count test commit"
  git -C "${TEST_REPO_DIR}" checkout --quiet development

  run _run_push "--branch main --skip-lint"

  [ "${status}" -eq 0 ]
  # Exactly 1 commit (commit B) is ahead of origin/main on the main branch.
  [[ "${output}" == *"Local ahead of origin/main: 1 commit(s)"* ]]
}

# ── Force-push lease resolution (narrowed fetch refspec) ──────────────────────

@test "force-push succeeds when fetch refspec does not cover the branch" {
  # Narrow origin's fetch refspec to only 'main', simulating a fork/CI clone
  # whose remote.origin.fetch never learns about other branches (repro of the
  # 'stale info' bug: bare --force-with-lease derives its expected value from
  # the local remote-tracking ref, resolved via the configured fetch refspec --
  # it does not query the remote directly).
  git -C "${TEST_REPO_DIR}" config --replace-all remote.origin.fetch \
    "+refs/heads/main:refs/remotes/origin/main"

  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature/x main
  echo "v1" >"${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: v1"
  git -C "${TEST_REPO_DIR}" push --quiet origin feature/x
  # A plain push (no -u/--set-upstream) does not create a local tracking ref,
  # and the narrowed refspec above would not cover it even if fetched --
  # this reproduces "never fetched under a narrowed refspec" exactly.
  git -C "${TEST_REPO_DIR}" update-ref -d refs/remotes/origin/feature/x 2>/dev/null || true

  # Rewrite history (amend) so the push genuinely requires --force.
  echo "v2" >"${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  git -C "${TEST_REPO_DIR}" commit --quiet --amend -m "feat: v2 (rewritten)"
  local expected_sha
  expected_sha=$(git -C "${TEST_REPO_DIR}" rev-parse feature/x)

  git -C "${TEST_REPO_DIR}" checkout --quiet development

  run _run_push "--branch feature/x --force --skip-lint"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"Unknown flag"* ]]

  local after_remote
  after_remote=$(git -C "${TEST_REPO_DIR}" ls-remote origin refs/heads/feature/x | cut -f1)
  [ "${after_remote}" = "${expected_sha}" ]
}

@test "force-push logs an explicit --force-with-lease=<ref>:<sha> matching the pre-push remote tip" {
  # Anti-regression guard: assert the actual git command line, not just the
  # exit code, so this fix can never silently degrade into bare --force (which
  # always "succeeds" but drops the safety check entirely).
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature/y main
  echo "v1" >"${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: v1"
  git -C "${TEST_REPO_DIR}" push --quiet origin feature/y
  local remote_tip
  remote_tip=$(git -C "${TEST_REPO_DIR}" rev-parse feature/y)

  echo "v2" >"${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  git -C "${TEST_REPO_DIR}" commit --quiet --amend -m "feat: v2 (rewritten)"

  git -C "${TEST_REPO_DIR}" checkout --quiet development

  run _run_push "--branch feature/y --force --skip-lint"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"--force-with-lease=refs/heads/feature/y:${remote_tip}"* ]]
}

@test "force-push to a branch absent on the remote uses an explicit empty lease" {
  # Empty '--force-with-lease=<ref>:' still guards against a branch being
  # created concurrently between the probe and the push (verified on git
  # 2.50.1: rejected with "stale info" if the ref already exists remotely) --
  # so "absent on the remote" must not mean "no lease at all".
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature/new development

  run _run_push "--branch feature/new --force --skip-lint"

  [ "${status}" -eq 0 ]
  # Boundary-checked, not a plain substring match: a bare substring match on
  # "...feature/new:" would still pass if a regression appended a stray SHA
  # (e.g. "...feature/new:d34dbeef"), since that string contains this one as
  # a prefix. Require the colon to be followed by whitespace/EOL instead, so
  # the lease value itself is proven empty.
  [[ "${output}" =~ --force-with-lease=refs/heads/feature/new:[[:space:]] ]]
  local after_remote
  after_remote=$(git -C "${TEST_REPO_DIR}" ls-remote origin refs/heads/feature/new | cut -f1)
  local expected_sha
  expected_sha=$(git -C "${TEST_REPO_DIR}" rev-parse feature/new)
  [ "${after_remote}" = "${expected_sha}" ]
}

@test "force-push after rebase (behind > 0) does not require confirmation" {
  # A rev-count "behind" is expected after any rewrite -- it must not gate
  # --force, or every legitimate rebase-then-force-push (rebase_safe.sh's
  # documented flow) would abort non-interactively.
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature/z main
  echo "v1" >"${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: v1"
  git -C "${TEST_REPO_DIR}" push --quiet origin feature/z

  echo "v2" >"${TEST_REPO_DIR}/feature.txt"
  git -C "${TEST_REPO_DIR}" add feature.txt
  git -C "${TEST_REPO_DIR}" commit --quiet --amend -m "feat: v2 (rewritten)"

  git -C "${TEST_REPO_DIR}" checkout --quiet development

  run _run_push "--branch feature/z --force --skip-lint"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"Continue push anyway?"* ]]
}

@test "force-push to source branch (development) blocked in non-interactive" {
  # bug: push_validated.sh only checks CGW_PROTECTED_BRANCHES (default=main);
  # CGW_SOURCE_BRANCH (development) is not included so --force proceeds silently.
  # Fixed by cgw_is_protected_branch which uses the canonical set
  # (CGW_TARGET ∪ CGW_SOURCE ∪ CGW_PROTECTED_BRANCHES).
  skip "bug #C3: push_validated.sh does not protect CGW_SOURCE_BRANCH -- unskip after protected-branch refactor"
  # development is the current branch (from setup) with a local remote.
  # CGW_PROTECTED_BRANCHES is left at its default (=main).
  # Force-pushing to development should be blocked because it is CGW_SOURCE_BRANCH.
  run _run_push "--force --dry-run --skip-lint"
  [ "${status}" -ne 0 ]
}

# ── behind-check fetch failure is surfaced (D2) ───────────────────────────────

@test "fetch failure warns that the behind-remote check may use stale data (D2)" {
  # ls-remote (reachability) keeps working, but the tracking-ref fetch fails --
  # shadow git so only `git fetch <remote> +refs/heads/...` errors out.
  local real_git
  real_git=$(command -v git)
  cat >"${MOCK_BIN_DIR}/git" <<GIT_MOCK
#!/usr/bin/env bash
if [[ "\${1:-}" == "fetch" && "\${3:-}" == +refs/heads/* ]]; then
  echo "fatal: simulated fetch failure" >&2
  exit 128
fi
exec "${real_git}" "\$@"
GIT_MOCK
  chmod +x "${MOCK_BIN_DIR}/git"

  run _run_push "--dry-run --skip-lint"
  [[ "${output}" == *"fetch of origin/development failed"* ]]
  [[ "${output}" == *"may use stale data"* ]]
}

# ── upstream tracking on first push ───────────────────────────────────────────

_commit_on_current_branch() {
  echo "$1" >"${TEST_REPO_DIR}/upstream_probe.txt"
  git -C "${TEST_REPO_DIR}" add upstream_probe.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: $1"
}

@test "first push of a new branch sets the upstream" {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature/new-work
  _commit_on_current_branch "first"
  run git -C "${TEST_REPO_DIR}" rev-parse --abbrev-ref "feature/new-work@{u}"
  [ "${status}" -ne 0 ]

  run _run_push "--skip-lint"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"setting it to origin/feature/new-work"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse --abbrev-ref 'feature/new-work@{u}')" = "origin/feature/new-work" ]
}

@test "an existing upstream is left unchanged, with a notice when its name differs" {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature/renamed
  _commit_on_current_branch "renamed"
  git -C "${TEST_REPO_DIR}" push --quiet origin feature/renamed:feature/other
  git -C "${TEST_REPO_DIR}" branch --set-upstream-to=origin/feature/other feature/renamed >/dev/null
  _commit_on_current_branch "renamed again"

  run _run_push "--skip-lint"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"tracks origin/feature/other"* ]]
  [[ "${output}" == *"git branch --set-upstream-to=origin/feature/renamed feature/renamed"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse --abbrev-ref 'feature/renamed@{u}')" = "origin/feature/other" ]
}

@test "the set-upstream-to hint is not printed when the push fails" {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature/stacked
  _commit_on_current_branch "stacked"
  git -C "${TEST_REPO_DIR}" branch --set-upstream-to=origin/development feature/stacked >/dev/null
  # A remote that rejects every push, so origin/feature/stacked never comes into being.
  local remote_dir
  remote_dir=$(git -C "${TEST_REPO_DIR}" remote get-url origin)
  mkdir -p "${remote_dir}/hooks"
  printf '#!/bin/sh\nexit 1\n' >"${remote_dir}/hooks/pre-receive"
  chmod +x "${remote_dir}/hooks/pre-receive"

  run _run_push "--skip-lint"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"upstream left unchanged"* ]]
  [[ "${output}" != *"--set-upstream-to"* ]]
}

@test "an upstream that already matches stays silent and unchanged" {
  _commit_on_current_branch "plain"
  run _run_push "--skip-lint"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"No upstream configured"* ]]
  [[ "${output}" != *"upstream left unchanged"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse --abbrev-ref 'development@{u}')" = "origin/development" ]
}

# ── --pushed-only / CGW_PUSH_LINT_SCOPE ───────────────────────────────────────

# A clean commit ahead of origin, plus an UNCOMMITTED type error and lint error.
_dirty_worktree_over_clean_commit() {
  install_mock_typecheck_content_aware
  install_mock_lint_content_aware
  export CGW_TYPECHECK_CMD=mock-typecheck
  echo "x = 1" >"${TEST_REPO_DIR}/clean.py"
  git -C "${TEST_REPO_DIR}" add clean.py
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: clean module"
  echo "TYPE_ERR LINT-BAD" >"${TEST_REPO_DIR}/clean.py"
}

@test "default scope checks the working tree: uncommitted type error blocks, with a --pushed-only hint" {
  _dirty_worktree_over_clean_commit
  run _run_push "--dry-run"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Typecheck failed"* ]]
  [[ "${output}" == *"--pushed-only"* ]]
}

@test "--pushed-only ignores uncommitted type and lint errors" {
  _dirty_worktree_over_clean_commit
  run _run_push "--dry-run --pushed-only"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"committed snapshot"* ]]
  # the typechecker ran inside a snapshot dir, not the project
  grep -q "cwd=.*cgw-snap" "${MOCK_BIN_DIR}/typecheck.log"
}

@test "CGW_PUSH_LINT_SCOPE=pushed behaves like --pushed-only" {
  _dirty_worktree_over_clean_commit
  export CGW_PUSH_LINT_SCOPE=pushed
  run _run_push "--dry-run"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"committed snapshot"* ]]
}

@test "--worktree overrides CGW_PUSH_LINT_SCOPE=pushed" {
  _dirty_worktree_over_clean_commit
  export CGW_PUSH_LINT_SCOPE=pushed
  run _run_push "--dry-run --worktree"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Typecheck failed"* ]]
}

@test "--pushed-only still blocks on a committed type error" {
  install_mock_typecheck_content_aware
  export CGW_TYPECHECK_CMD=mock-typecheck
  echo "TYPE_ERR" >"${TEST_REPO_DIR}/bad.py"
  git -C "${TEST_REPO_DIR}" add bad.py
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: bad module"
  run _run_push "--dry-run --pushed-only"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Typecheck failed"* ]]
}

@test "--pushed-only lints only files the push changes (already-pushed bad file is not re-linted)" {
  install_mock_lint_content_aware
  echo "LINT-BAD" >"${TEST_REPO_DIR}/old_bad.py"
  git -C "${TEST_REPO_DIR}" add old_bad.py
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: old bad"
  git -C "${TEST_REPO_DIR}" push --quiet origin development
  echo "ok = 1" >"${TEST_REPO_DIR}/new_ok.py"
  git -C "${TEST_REPO_DIR}" add new_ok.py
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: new ok"
  run _run_push "--dry-run --pushed-only"
  [ "${status}" -eq 0 ]
  run ! grep -q "old_bad.py" "${MOCK_BIN_DIR}/ruff.log"
  grep -q "new_ok.py" "${MOCK_BIN_DIR}/ruff.log"
}

@test "--pushed-only on a new branch lints the unpushed commits" {
  install_mock_lint_content_aware
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature/scoped
  echo "LINT-BAD" >"${TEST_REPO_DIR}/branch_bad.py"
  git -C "${TEST_REPO_DIR}" add branch_bad.py
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: branch bad"
  run _run_push "--dry-run --pushed-only"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Lint check failed"* ]]
}

@test "an invalid CGW_PUSH_LINT_SCOPE is rejected" {
  # _config.sh resets an invalid enum to its default with a warning, so the
  # push proceeds in worktree scope rather than guessing.
  export CGW_PUSH_LINT_SCOPE=bogus
  run _run_push "--dry-run --skip-lint"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"CGW_PUSH_LINT_SCOPE"* ]]
}

@test "--pushed-only: a snapshot setup failure is fatal and never offers 'push anyway'" {
  install_mock_lint_content_aware
  echo "ok = 1" >"${TEST_REPO_DIR}/ok.py"
  git -C "${TEST_REPO_DIR}" add ok.py
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: ok"
  # Make the snapshot directory uncreatable: TMPDIR points at a file.
  : >"${TEST_TMPDIR}/not-a-dir"
  export TMPDIR="${TEST_TMPDIR}/not-a-dir"
  run _run_push "--dry-run --pushed-only"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"checks did not run"* ]]
  [[ "${output}" != *"Push anyway despite lint errors"* ]]
}

@test "--pushed-only: a local branch named origin/<target> does not shadow the remote base" {
  install_mock_lint_content_aware
  git -C "${TEST_REPO_DIR}" push --quiet origin development
  git -C "${TEST_REPO_DIR}" branch origin/development HEAD
  echo "LINT-BAD" >"${TEST_REPO_DIR}/bad.py"
  git -C "${TEST_REPO_DIR}" add bad.py
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: bad"
  run _run_push "--dry-run --pushed-only"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Lint check failed"* ]]
}

# ── merged/closed-PR check ────────────────────────────────────────────────────
#
# On 2026-12-13 a review fix was pushed to a PR's branch 20 minutes after that PR
# was merged: the commit was in no merge. push_validated.sh now looks the branch's
# PRs up with gh and refuses when the newest is MERGED or CLOSED and none is open.

# _github_origin — origin gets a github.com URL (gh needs an owner/repo), rewritten
# to the local bare remote; then a feature branch with one unpushed commit.
_github_origin() {
  local fake_url="https://github.com/forkni/claude-git-workflow.git"
  git -C "${TEST_REPO_DIR}" config remote.origin.url "${fake_url}"
  git -C "${TEST_REPO_DIR}" config "url.${TEST_REMOTE_DIR}.insteadOf" "${fake_url}"
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature/fix
  echo "fix" >"${TEST_REPO_DIR}/fix.txt"
  git -C "${TEST_REPO_DIR}" add fix.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: review fix"
}

_MERGED_267='267\tMERGED\t2026-12-13T13:06:00Z\t2026-12-13T13:06:00Z\t2026-12-13T10:00:00Z\tmain\thttps://github.com/forkni/claude-git-workflow/pull/267'

_remote_has_feature() {
  git -C "${TEST_REPO_DIR}" ls-remote --exit-code "${TEST_REMOTE_DIR}" refs/heads/feature/fix >/dev/null 2>&1
}

@test "closed-PR check: a merged PR and none open refuses the push" {
  install_mock_gh
  _github_origin
  export MOCK_GH_PR_LIST_HEAD="${_MERGED_267}"
  run _run_push "--skip-lint"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"PR 267 was merged at 2026-12-13T13:06:00Z: push to a new branch from main and open a new PR (--allow-closed-pr pushes anyway)"* ]]
  grep -q -- "pr list --repo forkni/claude-git-workflow --head feature/fix --state all" "${MOCK_BIN_DIR}/gh.log"
  run ! _remote_has_feature
}

@test "closed-PR check: a PR closed without a merge refuses the push" {
  install_mock_gh
  _github_origin
  export MOCK_GH_PR_LIST_HEAD='88\tCLOSED\t-\t2026-12-12T09:00:00Z\t2026-12-12T08:00:00Z\tdevelopment\thttps://github.com/forkni/claude-git-workflow/pull/88'
  run _run_push "--skip-lint"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"PR 88 was closed without a merge at 2026-12-12T09:00:00Z: push to a new branch from development"* ]]
  run ! _remote_has_feature
}

@test "closed-PR check: the newest PR (by creation time) is the one reported" {
  install_mock_gh
  _github_origin
  # The older PR comes first, so the newer one must replace it. gh on Windows can end
  # rows with CR: stripped before parsing.
  export MOCK_GH_PR_LIST_HEAD="200\tCLOSED\t-\t2026-12-01T00:00:00Z\t2026-11-30T00:00:00Z\tmain\thttps://github.com/forkni/claude-git-workflow/pull/200\r\n${_MERGED_267}\r"
  run _run_push "--skip-lint"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"PR 267 was merged"* ]]
}

@test "closed-PR check: an open PR next to merged ones lets the push through" {
  install_mock_gh
  _github_origin
  export MOCK_GH_PR_LIST_HEAD="${_MERGED_267}\n300\tOPEN\t-\t-\t2026-12-13T14:00:00Z\tmain\thttps://github.com/forkni/claude-git-workflow/pull/300"
  run _run_push "--skip-lint"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PR 300 is open"* ]]
  _remote_has_feature
}

@test "closed-PR check: a branch with no PR yet is pushed" {
  install_mock_gh
  _github_origin
  run _run_push "--skip-lint"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"No PR for feature/fix yet"* ]]
  _remote_has_feature
}

@test "closed-PR check: a failing gh lookup warns once and pushes" {
  install_mock_gh
  _github_origin
  export MOCK_GH_PR_LIST_HEAD="${_MERGED_267}"
  export MOCK_GH_PR_LIST_HEAD_EXIT=1
  run _run_push "--skip-lint"
  [ "${status}" -eq 0 ]
  [ "$(grep -c "PR lookup failed" <<<"${output}")" -eq 1 ]
  _remote_has_feature
}

@test "closed-PR check: --allow-closed-pr skips the lookup and pushes" {
  install_mock_gh
  _github_origin
  export MOCK_GH_PR_LIST_HEAD="${_MERGED_267}"
  run _run_push "--skip-lint --allow-closed-pr"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Skipped: --allow-closed-pr"* ]]
  run ! grep -q "pr list" "${MOCK_BIN_DIR}/gh.log"
  _remote_has_feature
}

@test "closed-PR check: --dry-run reports the refusal, runs the other checks and exits 1" {
  install_mock_gh
  _github_origin
  export MOCK_GH_PR_LIST_HEAD="${_MERGED_267}"
  run _run_push "--skip-lint --dry-run"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"[DRY RUN] A push would stop here: PR 267 was merged"* ]]
  [[ "${output}" == *"Commits to be pushed"* ]]
  [[ "${output}" == *"A push would stop at the PR state check"* ]]
  run ! _remote_has_feature
}

@test "closed-PR check: --dry-run with an open PR exits 0" {
  install_mock_gh
  _github_origin
  export MOCK_GH_PR_LIST_HEAD='300\tOPEN\t-\t-\t2026-12-13T14:00:00Z\tmain\thttps://github.com/forkni/claude-git-workflow/pull/300'
  run _run_push "--skip-lint --dry-run"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PR 300 is open"* ]]
}

@test "closed-PR check: a long-lived branch (CGW_SOURCE_BRANCH) is not looked up" {
  install_mock_gh
  _github_origin
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  export CGW_SOURCE_BRANCH=development
  export MOCK_GH_PR_LIST_HEAD="${_MERGED_267}"
  run _run_push "--skip-lint --dry-run"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Skipped: development is a long-lived branch"* ]]
  run ! grep -q "pr list" "${MOCK_BIN_DIR}/gh.log"
}

@test "closed-PR check: a non-github.com remote is not looked up" {
  install_mock_gh
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature/local
  run _run_push "--skip-lint --dry-run"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Skipped: origin is not a github.com remote"* ]]
  run ! grep -q "pr list" "${MOCK_BIN_DIR}/gh.log"
}

# _fork_remote — origin becomes the upstream repo (upstream-owner/claude-git-workflow) and a
# `fork` remote (forkni/claude-git-workflow, a second bare repo in FORK_DIR) is CGW_REMOTE.
_fork_remote() {
  local up_url="https://github.com/upstream-owner/claude-git-workflow.git"
  local fork_url="https://github.com/forkni/claude-git-workflow.git"
  git -C "${TEST_REPO_DIR}" config --unset-all "url.${TEST_REMOTE_DIR}.insteadOf"
  git -C "${TEST_REPO_DIR}" config remote.origin.url "${up_url}"
  git -C "${TEST_REPO_DIR}" config "url.${TEST_REMOTE_DIR}.insteadOf" "${up_url}"
  FORK_DIR="${TEST_TMPDIR}/fork.git"
  create_bare_remote "${FORK_DIR}"
  git -C "${TEST_REPO_DIR}" remote add fork "${fork_url}"
  git -C "${TEST_REPO_DIR}" config "url.${FORK_DIR}.insteadOf" "${fork_url}"
  export CGW_REMOTE=fork
}

_OPEN_300='300\tOPEN\t-\t-\t2026-12-13T14:00:00Z\tmain\thttps://github.com/forkni/claude-git-workflow/pull/300'

@test "closed-PR check: a fork push (CGW_REMOTE=fork) finds the merged PR in the upstream repo" {
  install_mock_gh
  _github_origin
  _fork_remote
  export MOCK_GH_PR_LIST_HEAD_upstream_owner_claude_git_workflow="${_MERGED_267}"
  run _run_push "--skip-lint"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"PR 267 was merged"* ]]
  grep -q -- "--repo forkni/claude-git-workflow --head feature/fix" "${MOCK_BIN_DIR}/gh.log"
  grep -q -- "--repo upstream-owner/claude-git-workflow --head feature/fix" "${MOCK_BIN_DIR}/gh.log"
  run ! git -C "${TEST_REPO_DIR}" ls-remote --exit-code "${FORK_DIR}" refs/heads/feature/fix
}

@test "closed-PR check: an open PR in the first repo stops the lookup (a failing upstream is not asked)" {
  install_mock_gh
  _github_origin
  _fork_remote
  export MOCK_GH_PR_LIST_HEAD_forkni_claude_git_workflow="${_OPEN_300}"
  export MOCK_GH_PR_LIST_HEAD_EXIT_upstream_owner_claude_git_workflow=1
  run _run_push "--skip-lint"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PR 300 is open"* ]]
  [[ "${output}" != *"PR lookup failed"* ]]
  run ! grep -q -- "--repo upstream-owner/claude-git-workflow" "${MOCK_BIN_DIR}/gh.log"
  git -C "${TEST_REPO_DIR}" ls-remote --exit-code "${FORK_DIR}" refs/heads/feature/fix
}

@test "closed-PR check: an open PR after a failed lookup pushes without the warning" {
  install_mock_gh
  _github_origin
  _fork_remote
  export MOCK_GH_PR_LIST_HEAD_EXIT_forkni_claude_git_workflow=1
  export MOCK_GH_PR_LIST_HEAD_upstream_owner_claude_git_workflow="${_OPEN_300}"
  run _run_push "--skip-lint"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PR 300 is open"* ]]
  [[ "${output}" != *"PR lookup failed"* ]]
}

@test "closed-PR check: a failed lookup and no open PR elsewhere still warns and pushes" {
  install_mock_gh
  _github_origin
  _fork_remote
  export MOCK_GH_PR_LIST_HEAD_EXIT_forkni_claude_git_workflow=1
  export MOCK_GH_PR_LIST_HEAD_upstream_owner_claude_git_workflow="${_MERGED_267}"
  run _run_push "--skip-lint"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PR lookup failed for forkni/claude-git-workflow (gh exit 1)"* ]]
}

@test "closed-PR check: the jq filter keeps only PRs whose head is this repo's branch" {
  _require_jq
  install_mock_gh
  _github_origin
  # A same-named branch of another fork has a merged PR; this repo's own PR is open.
  # gh's raw JSON goes through the script's real --jq expression.
  export MOCK_GH_PR_LIST_HEAD_JSON='[
    {"number":267,"state":"MERGED","mergedAt":"2026-12-13T13:06:00Z","closedAt":"2026-12-13T13:06:00Z","createdAt":"2026-12-13T10:00:00Z","baseRefName":"main","url":"u267","headRepository":{"name":"claude-git-workflow"},"headRepositoryOwner":{"login":"someone-else"}},
    {"number":250,"state":"OPEN","mergedAt":null,"closedAt":null,"createdAt":"2026-12-12T10:00:00Z","baseRefName":"main","url":"u250","headRepository":{"name":"Claude-Git-Workflow"},"headRepositoryOwner":{"login":"Forkni"}},
    {"number":240,"state":"MERGED","mergedAt":"2026-12-11T00:00:00Z","closedAt":"2026-12-11T00:00:00Z","createdAt":"2026-12-10T00:00:00Z","baseRefName":"main","url":"u240","headRepository":null,"headRepositoryOwner":null}
  ]'
  run _run_push "--skip-lint --dry-run"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PR 250 is open: u250"* ]]
  # Without the open PR, the other fork's newer merged PR is still not the one reported.
  export MOCK_GH_PR_LIST_HEAD_JSON='[
    {"number":267,"state":"MERGED","mergedAt":"2026-12-13T13:06:00Z","closedAt":"2026-12-13T13:06:00Z","createdAt":"2026-12-13T10:00:00Z","baseRefName":"main","url":"u267","headRepository":{"name":"claude-git-workflow"},"headRepositoryOwner":{"login":"someone-else"}},
    {"number":250,"state":"MERGED","mergedAt":"2026-12-12T11:00:00Z","closedAt":"2026-12-12T11:00:00Z","createdAt":"2026-12-12T10:00:00Z","baseRefName":"main","url":"u250","headRepository":{"name":"claude-git-workflow"},"headRepositoryOwner":{"login":"forkni"}}
  ]'
  run _run_push "--skip-lint --dry-run"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"PR 250 was merged at 2026-12-12T11:00:00Z"* ]]
}
