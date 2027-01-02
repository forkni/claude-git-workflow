#!/usr/bin/env bats
# tests/integration/create_pr.bats - Integration tests for create_pr.sh
# Runs: bats tests/integration/create_pr.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

setup() {
  create_test_repo_with_remote
  setup_mock_bin
  # Default origin to a resolvable github.com URL (redirected to the local
  # bare remote via insteadOf) so tests that aren't specifically about
  # URL-shape parsing exercise the realistic path: create_pr.sh now fails
  # closed (exit 1) when origin can't be resolved to an owner/repo, so every
  # test that expects the script to actually run needs a resolvable origin.
  # The "non-github origin" test below explicitly reverts this.
  _use_fake_github_origin
  # Start on development which is already 1 commit ahead of main
  git -C "${TEST_REPO_DIR}" checkout development
}

teardown() {
  cleanup_test_repo
}

_run_create_pr() {
  # PATH is already set correctly by setup_mock_bin (MOCK_BIN_DIR prepended and exported).
  # Merge stderr into stdout (2>&1) so that err() messages appear in $output for assertions.
  # PROJECT_ROOT must be pinned to TEST_REPO_DIR so scripts don't auto-detect the real CGW repo.
  (
    cd "${TEST_REPO_DIR}" || exit 1
    export SCRIPT_DIR="${CGW_PROJECT_ROOT}/scripts/git"
    export PROJECT_ROOT="${TEST_REPO_DIR}"
    export CGW_SOURCE_BRANCH=development
    export CGW_TARGET_BRANCH=main
    export CGW_NON_INTERACTIVE=1
    bash "${CGW_PROJECT_ROOT}/scripts/git/create_pr.sh" "$@"
  ) 2>&1
}

# ── No gh in PATH ─────────────────────────────────────────────────────────────

@test "no gh CLI in PATH exits 1" {
  hide_gh
  run _run_create_pr
  [ "${status}" -eq 1 ]
}

@test "no gh CLI output mentions install" {
  hide_gh
  run _run_create_pr
  [[ "${output}" == *"gh"* ]] || [[ "${output}" == *"CLI"* ]] || [[ "${output}" == *"install"* ]]
}

# ── gh CLI not authenticated ──────────────────────────────────────────────────

@test "gh not authenticated exits 1" {
  install_mock_gh_no_auth
  run _run_create_pr
  [ "${status}" -eq 1 ]
}

@test "gh not authenticated output mentions auth" {
  install_mock_gh_no_auth
  run _run_create_pr
  [[ "${output}" == *"auth"* ]] || [[ "${output}" == *"login"* ]]
}

# ── Source == target branch ───────────────────────────────────────────────────

@test "source == target branch exits 1" {
  install_mock_gh
  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_SOURCE_BRANCH=main
    export CGW_TARGET_BRANCH=main
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/create_pr.sh'
  "
  [ "${status}" -eq 1 ]
}

# ── No source branch configured ──────────────────────────────────────────────

# CGW_SOURCE_BRANCH has no default (see _config.sh), so a repo whose .cgw.conf
# does not set it reaches create_pr.sh with an empty source. That must produce
# the same "No source branch configured" error as validate_branch_pair, not
# "Source branch '' does not exist locally".
@test "no source branch configured: exits 1 and says so, not \"Source branch ''\"" {
  install_mock_gh
  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_SOURCE_BRANCH=''
    export CGW_TARGET_BRANCH=main
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/create_pr.sh' 2>&1
  "
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"No source branch configured"* ]]
  [[ "${output}" == *"--source"* ]]
  [[ "${output}" != *"Source branch ''"* ]]
}

@test "no source branch configured: --source still works" {
  install_mock_gh
  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_SOURCE_BRANCH=''
    export CGW_TARGET_BRANCH=main
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/create_pr.sh' --source development --dry-run 2>&1
  "
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"DRY RUN"* ]]
}

# ── Source branch not pushed to remote ───────────────────────────────────────

@test "source branch not pushed exits 1" {
  install_mock_gh
  # Create a local-only branch that is not on remote
  git -C "${TEST_REPO_DIR}" checkout -b local-only-branch
  echo "x" > "${TEST_REPO_DIR}/x.txt"
  git -C "${TEST_REPO_DIR}" add x.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: local only"
  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_SOURCE_BRANCH=local-only-branch
    export CGW_TARGET_BRANCH=main
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/create_pr.sh'
  "
  [ "${status}" -eq 1 ]
}

# ── No commits ahead ─────────────────────────────────────────────────────────

@test "no commits ahead of target exits 1" {
  install_mock_gh
  # Reset development to match main so 0 commits ahead (distinct branches, no divergence)
  git -C "${TEST_REPO_DIR}" checkout development
  git -C "${TEST_REPO_DIR}" reset --hard main
  git -C "${TEST_REPO_DIR}" push --quiet --force origin development
  git -C "${TEST_REPO_DIR}" checkout main
  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_SOURCE_BRANCH=development
    export CGW_TARGET_BRANCH=main
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/create_pr.sh'
  "
  [ "${status}" -eq 1 ]
}

# ── --dry-run ─────────────────────────────────────────────────────────────────

@test "--dry-run exits 0 and shows preview" {
  install_mock_gh
  run _run_create_pr "--dry-run"
  [ "${status}" -eq 0 ]
}

@test "--dry-run output contains DRY RUN" {
  install_mock_gh
  run _run_create_pr "--dry-run"
  [[ "${output}" == *"DRY"* ]] || [[ "${output}" == *"dry"* ]] || [[ "${output}" == *"preview"* ]]
}

@test "--dry-run does not call gh pr create" {
  install_mock_gh
  _run_create_pr "--dry-run" || true
  # gh mock log should not contain "pr create"
  if [ -f "${MOCK_BIN_DIR}/gh.log" ]; then
    ! grep -q "pr create" "${MOCK_BIN_DIR}/gh.log"
  fi
}

# ── Title auto-generation ─────────────────────────────────────────────────────

@test "single commit: PR title equals commit subject" {
  install_mock_gh
  # Repo fixture has exactly 1 commit ahead (feat: dev commit)
  run _run_create_pr "--dry-run"
  [[ "${output}" == *"dev commit"* ]] || [[ "${output}" == *"feat:"* ]]
}

@test "multiple commits: PR title is generic merge title" {
  install_mock_gh
  # Add a second commit ahead
  echo "extra" > "${TEST_REPO_DIR}/extra.txt"
  git -C "${TEST_REPO_DIR}" add extra.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: extra file"
  git -C "${TEST_REPO_DIR}" push --quiet origin development
  run _run_create_pr "--dry-run"
  [[ "${output}" == *"merge:"* ]] || [[ "${output}" == *"development"* ]]
}

# ── --task ────────────────────────────────────────────────────────────────────

@test "--task appends the bracketed id to the auto-generated title" {
  install_mock_gh
  run _run_create_pr --task TZ-231
  [ "${status}" -eq 0 ]
  grep -qF -- "--title feat: dev commit [TZ-231]" "${MOCK_BIN_DIR}/gh.log"
}

@test "--task appends to a --title override, in either flag order" {
  install_mock_gh
  run _run_create_pr --task TZ-7 --title "docs: rule"
  [ "${status}" -eq 0 ]
  grep -qF -- "--title docs: rule [TZ-7]" "${MOCK_BIN_DIR}/gh.log"
}

@test "--task is repeatable, one bracket per id" {
  install_mock_gh
  run _run_create_pr --dry-run --title "fix: x" --task TZ-12 --task TZ-34
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Title:  fix: x [TZ-12] [TZ-34]"* ]]
}

@test "--task does not repeat an id the title already carries" {
  install_mock_gh
  run _run_create_pr --dry-run --title "fix: x [TZ-12] [TZ-34]" --task TZ-12 --task TZ-34
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Title:  fix: x [TZ-12] [TZ-34]"* ]]
  [[ "${output}" != *"[TZ-34] [TZ-12]"* ]]
}

@test "--task no-task appends [no-task]" {
  install_mock_gh
  run _run_create_pr --dry-run --task no-task
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Title:  feat: dev commit [no-task]"* ]]
}

@test "--task rejects a malformed id and creates no PR" {
  install_mock_gh
  run _run_create_pr --task "TZ 231"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"--task requires an id like TZ-123"* ]]
  ! grep -q "pr create" "${MOCK_BIN_DIR}/gh.log" 2>/dev/null
}

@test "--task without a value exits 1" {
  install_mock_gh
  run _run_create_pr --task
  [ "${status}" -eq 1 ]
}

# ── --draft flag ──────────────────────────────────────────────────────────────

@test "--draft passes --draft to gh pr create" {
  install_mock_gh
  _run_create_pr "--draft" || true
  if [ -f "${MOCK_BIN_DIR}/gh.log" ]; then
    grep -q "\-\-draft" "${MOCK_BIN_DIR}/gh.log"
  fi
}

# ── --body / --body-file ──────────────────────────────────────────────────────

@test "no body flag: gh receives the auto-generated body on stdin" {
  install_mock_gh
  run _run_create_pr
  [ "${status}" -eq 0 ]
  grep -q "## Changes" "${MOCK_BIN_DIR}/gh.body"
  grep -q "dev commit" "${MOCK_BIN_DIR}/gh.body"
}

@test "--body replaces the auto-generated body verbatim" {
  install_mock_gh
  run _run_create_pr --body "Hand-written body"
  [ "${status}" -eq 0 ]
  [ "$(cat "${MOCK_BIN_DIR}/gh.body")" = "Hand-written body" ]
  ! grep -q "## Changes" "${MOCK_BIN_DIR}/gh.body"
}

@test "--body-file reads a relative path against the caller's cwd" {
  install_mock_gh
  local callerdir="${BATS_TEST_TMPDIR}/caller"
  mkdir -p "${callerdir}"
  printf '## Summary\n\nFrom a file.\n' >"${callerdir}/body.md"
  run bash -c '
    cd "$1" || exit 1
    export SCRIPT_DIR="${CGW_PROJECT_ROOT}/scripts/git" PROJECT_ROOT="$2"
    export CGW_SOURCE_BRANCH=development CGW_TARGET_BRANCH=main CGW_NON_INTERACTIVE=1
    bash "${CGW_PROJECT_ROOT}/scripts/git/create_pr.sh" --body-file body.md 2>&1
  ' _ "${callerdir}" "${TEST_REPO_DIR}"
  [ "${status}" -eq 0 ]
  [ "$(cat "${MOCK_BIN_DIR}/gh.body")" = "$(printf '## Summary\n\nFrom a file.')" ]
}

@test "--body and --body-file together exit 1" {
  install_mock_gh
  echo "x" >"${BATS_TEST_TMPDIR}/b.md"
  run _run_create_pr --body "x" --body-file "${BATS_TEST_TMPDIR}/b.md"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"mutually exclusive"* ]]
}

@test "--body-file with a missing file exits 1" {
  install_mock_gh
  run _run_create_pr --body-file "${BATS_TEST_TMPDIR}/nope.md"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"cannot read"* ]]
}

@test "--body-file with an empty file exits 1" {
  install_mock_gh
  : >"${BATS_TEST_TMPDIR}/empty.md"
  run _run_create_pr --body-file "${BATS_TEST_TMPDIR}/empty.md"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"is empty"* ]]
}

@test "--body-file - (stdin) is rejected" {
  install_mock_gh
  run _run_create_pr --body-file -
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"does not accept '-'"* ]]
}

@test "--body with an empty value exits 1" {
  install_mock_gh
  run _run_create_pr --body ""
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"--body requires a non-empty value"* ]]
}

@test "--dry-run --body shows the body and does not call gh pr create" {
  install_mock_gh
  run _run_create_pr --dry-run --body "Preview me"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Preview me"* ]]
  if [ -f "${MOCK_BIN_DIR}/gh.log" ]; then
    ! grep -q "pr create" "${MOCK_BIN_DIR}/gh.log"
  fi
}

# ── Successful PR creation ────────────────────────────────────────────────────

@test "successful PR creation exits 0" {
  install_mock_gh
  run _run_create_pr
  [ "${status}" -eq 0 ]
}

@test "successful PR output contains PR URL" {
  install_mock_gh
  run _run_create_pr
  [[ "${output}" == *"github.com"* ]] || [[ "${output}" == *"pull/"* ]]
}

@test "successful PR output reports the PR number and the pushed head SHA for the CI gate" {
  install_mock_gh
  local pushed
  pushed=$(git -C "${TEST_REMOTE_DIR}" rev-parse refs/heads/development)
  run _run_create_pr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PR number: 42"* ]]
  [[ "${output}" == *"Head SHA: ${pushed}"* ]]
}

@test "the last line names the next steps: the CI gate and a review" {
  install_mock_gh
  install_wrappers "${TEST_REPO_DIR}"
  local pushed
  pushed=$(git -C "${TEST_REMOTE_DIR}" rev-parse refs/heads/development)
  run _run_create_pr
  [ "${status}" -eq 0 ]
  [ "${lines[${#lines[@]} - 1]}" == "NEXT: (1) CI gate: ./scripts/git/verify_ci.sh --pr 42 --sha ${pushed} (2) a review of PR #42 before the merge" ]
  [[ "${output}" != *"readonly"* && "${output}" != *": line "* ]] # no shell error on the way
  CGW_CI_VERIFY=0 run _run_create_pr
  [ "${status}" -eq 0 ]
  [ "${lines[${#lines[@]} - 1]}" == "NEXT: (1) a review of PR #42 before the merge" ]
}

@test "NEXT: the CI gate works from a subfolder, and from a worktree without the wrappers" {
  install_mock_gh
  install_wrappers "${TEST_REPO_DIR}"
  local dir gate
  mkdir "${TEST_REPO_DIR}/sub"
  git -C "${TEST_REPO_DIR}" worktree add --quiet --detach "${TEST_TMPDIR}/wt" development
  for dir in "${TEST_REPO_DIR}/sub" "${TEST_TMPDIR}/wt"; do
    run bash -c "cd '${dir}' && env -u SCRIPT_DIR -u PROJECT_ROOT CGW_NON_INTERACTIVE=1 CGW_SOURCE_BRANCH=development CGW_TARGET_BRANCH=main bash '${TEST_REPO_DIR}/scripts/git/create_pr.sh' 2>&1"
    [ "${status}" -eq 0 ]
    gate=$(sed -E 's/^NEXT: \(1\) CI gate: //; s/ \(2\) .*$//' <<<"${lines[${#lines[@]} - 1]}")
    run_printed "${dir}" "${gate}"
    [[ "${output}" == *"CI: "* ]] # any verdict: the gate ran
  done
}

@test "NEXT: keeps a remote other than origin, and a log error does not fail the created PR" {
  install_mock_gh
  install_wrappers "${TEST_REPO_DIR}"
  git -C "${TEST_REPO_DIR}" remote rename origin up 2>/dev/null
  local real
  real=$(command -v tee)
  cat >"${MOCK_BIN_DIR}/tee" <<EOF
#!/usr/bin/env bash
in=\$(cat; echo x)
printf '%s' "\${in%x}" | "${real}" "\$@"
[[ "\${in}" != NEXT:* ]]
EOF
  chmod +x "${MOCK_BIN_DIR}/tee"
  CGW_REMOTE=up run _run_create_pr
  [ "${status}" -eq 0 ]
  [[ "${lines[${#lines[@]} - 1]}" == "NEXT: (1) CI gate: CGW_REMOTE=up ./scripts/git/verify_ci.sh --pr 42 --sha "* ]]
}

@test "no NEXT: line for a dry run or a PR that was not created" {
  install_mock_gh
  run _run_create_pr --dry-run
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"NEXT:"* ]]
  export MOCK_GH_PR_EXIT=1
  install_mock_gh
  run _run_create_pr
  [ "${status}" -eq 1 ]
  [[ "${output}" != *"NEXT:"* ]]
}

@test "PR number is still reported when gh's URL line ends in a carriage return" {
  install_mock_gh
  export MOCK_GH_CREATE_OUTPUT='https://github.com/owner/repo/pull/42\r'
  run _run_create_pr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PR number: 42"* ]]
}

@test "unparseable gh output warns loudly instead of silently omitting the PR number" {
  install_mock_gh
  export MOCK_GH_CREATE_OUTPUT='created (no url here)'
  run _run_create_pr
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"PR number:"* ]]
  [[ "${output}" == *"Could not parse the PR number"* ]]
  [[ "${output}" != *"NEXT:"* ]]
}

# ── Explicit --repo (fork/upstream default-resolution bug) ──────────────────
# Reproduces the fork/upstream repo shape offline: origin's *configured* URL
# is rewritten to a fake github.com URL, but `url.<bare-dir>.insteadOf` sends
# all real git transport (fetch/push/ls-remote) transparently to the local
# bare remote already set up by create_test_repo_with_remote. This lets
# cgw_remote_owner_repo "see" a github.com URL and parse it, while the rest of
# the script still runs fully offline against the local bare repo.
#
# Without --repo, `gh pr create` resolves its own target repo and -- when the
# remote is a fork -- defaults to the fork's parent/upstream repo instead of
# origin itself. Asserting the exact --repo value in gh.log is red-capable:
# before the fix, create_pr.sh never passed --repo at all.
#
# setup() also calls this for every test in the file: create_pr.sh now fails
# closed when origin can't be resolved, so any test that expects the script
# to run to completion needs a resolvable origin, not just the two tests
# below that assert on the resolved --repo value itself.

_use_fake_github_origin() {
  local fake_url="https://github.com/forkni/claude-git-workflow.git"
  git -C "${TEST_REPO_DIR}" config remote.origin.url "${fake_url}"
  git -C "${TEST_REPO_DIR}" config "url.${TEST_REMOTE_DIR}.insteadOf" "${fake_url}"
}

@test "fork-shaped origin: passes explicit --repo resolved from origin's URL" {
  install_mock_gh
  _use_fake_github_origin
  run _run_create_pr
  [ "${status}" -eq 0 ]
  grep -q -- "--repo forkni/claude-git-workflow" "${MOCK_BIN_DIR}/gh.log"
}

@test "fork-shaped origin: --dry-run preview shows the resolved repo" {
  install_mock_gh
  _use_fake_github_origin
  run _run_create_pr "--dry-run"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"forkni/claude-git-workflow"* ]]
}

@test "non-github origin: refuses gh pr create without --repo (fails closed)" {
  install_mock_gh
  # Undo setup()'s default fake-github origin: this test exercises the case
  # where origin genuinely can't be resolved to a github.com owner/repo (e.g.
  # a local bare path, or a self-hosted git server) -- create_pr.sh must
  # abort rather than let gh fall back to its own (unsafe) repo resolution.
  git -C "${TEST_REPO_DIR}" config remote.origin.url "${TEST_REMOTE_DIR}"
  run _run_create_pr
  [ "${status}" -eq 1 ]
  if [ -f "${MOCK_BIN_DIR}/gh.log" ]; then
    ! grep -q "pr create" "${MOCK_BIN_DIR}/gh.log"
  fi
  [[ "${output}" == *"--repo"* ]]
}

# ── Cross-repo PR (--base-remote) ────────────────────────────────────────────
#
# A fork (origin = forkni/claude-git-workflow) opens a PR into its upstream
# (upstream-owner/claude-git-workflow). Before --base-remote, create_pr.sh used
# CGW_REMOTE for every role: the base repo, a bare --head, and both branch
# checks. So the PR either opened inside the fork or failed the source check.

_add_fake_upstream() {
  local fake_url="${1:-https://github.com/upstream-owner/claude-git-workflow.git}"
  UPSTREAM_DIR="${TEST_TMPDIR}/upstream.git"
  create_bare_remote "${UPSTREAM_DIR}"
  git -C "${TEST_REPO_DIR}" remote add upstream "${fake_url}"
  git -C "${TEST_REPO_DIR}" config "url.${UPSTREAM_DIR}.insteadOf" "${fake_url}"
  # Upstream has main only: the fork's development branch is not on it.
  git -C "${TEST_REPO_DIR}" push --quiet upstream main
}

@test "cross-repo: --base-remote targets the base repo with an owner-qualified head" {
  install_mock_gh
  _add_fake_upstream
  run _run_create_pr --base-remote upstream
  [ "${status}" -eq 0 ]
  grep -q -- "--repo upstream-owner/claude-git-workflow" "${MOCK_BIN_DIR}/gh.log"
  grep -q -- "--head forkni:development" "${MOCK_BIN_DIR}/gh.log"
  grep -q -- "--base main" "${MOCK_BIN_DIR}/gh.log"
}

@test "cross-repo: prints the CI gate call against the base remote" {
  install_mock_gh
  install_wrappers "${TEST_REPO_DIR}"
  _add_fake_upstream
  run _run_create_pr --base-remote upstream
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"CI gate: CGW_REMOTE=upstream ./scripts/git/verify_ci.sh --pr 42 --sha "* ]]
  [[ "${lines[${#lines[@]} - 1]}" == "NEXT: (1) CI gate: CGW_REMOTE=upstream ./scripts/git/verify_ci.sh --pr 42 --sha "*" (2) a review of PR #42 before the merge" ]]
}

@test "cross-repo: the NEXT: gate names origin when .cgw.conf names the fork" {
  install_mock_gh
  install_wrappers "${TEST_REPO_DIR}"
  _add_fake_upstream "https://github.com/fork-owner/claude-git-workflow.git"
  git -C "${TEST_REPO_DIR}" remote rename upstream fork 2>/dev/null
  git -C "${TEST_REPO_DIR}" push --quiet fork development
  echo 'CGW_REMOTE="fork"' >"${TEST_REPO_DIR}/.cgw.conf"
  run _run_create_pr --base-remote origin
  [ "${status}" -eq 0 ]
  grep -q -- "--repo forkni/claude-git-workflow" "${MOCK_BIN_DIR}/gh.log"
  [[ "${lines[${#lines[@]} - 1]}" == "NEXT: (1) CI gate: CGW_REMOTE=origin ./scripts/git/verify_ci.sh --pr 42 --sha "* ]]
  # The fork comes from an environment that can still be there for the next call.
  rm "${TEST_REPO_DIR}/.cgw.conf"
  CGW_REMOTE=fork run _run_create_pr --base-remote origin
  [ "${status}" -eq 0 ]
  [[ "${lines[${#lines[@]} - 1]}" == "NEXT: (1) CI gate: CGW_REMOTE=origin ./scripts/git/verify_ci.sh --pr 42 --sha "* ]]
}

@test "cross-repo: --dry-run preview shows the base repo and the qualified head" {
  install_mock_gh
  _add_fake_upstream
  run _run_create_pr --dry-run --base-remote upstream
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"upstream-owner/claude-git-workflow"* ]]
  [[ "${output}" == *"forkni:development"* ]]
  if [ -f "${MOCK_BIN_DIR}/gh.log" ]; then
    ! grep -q "pr create" "${MOCK_BIN_DIR}/gh.log"
  fi
}

@test "cross-repo: an unknown --base-remote exits 1 and creates no PR" {
  install_mock_gh
  run _run_create_pr --base-remote nosuch
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"nosuch"* ]]
  if [ -f "${MOCK_BIN_DIR}/gh.log" ]; then
    ! grep -q "pr create" "${MOCK_BIN_DIR}/gh.log"
  fi
}

@test "cross-repo: --base-remote without a value exits 1" {
  install_mock_gh
  run _run_create_pr --base-remote
  [ "${status}" -eq 1 ]
}

@test "cross-repo: a target branch missing on the base remote exits 1" {
  install_mock_gh
  _add_fake_upstream
  git -C "${TEST_REPO_DIR}" branch release main
  git -C "${TEST_REPO_DIR}" push --quiet origin release
  run _run_create_pr --base-remote upstream --target release
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"does not exist on upstream"* ]]
  if [ -f "${MOCK_BIN_DIR}/gh.log" ]; then
    ! grep -q "pr create" "${MOCK_BIN_DIR}/gh.log"
  fi
}

@test "cross-repo: --base-remote naming CGW_REMOTE keeps a bare --head" {
  install_mock_gh
  run _run_create_pr --base-remote origin
  [ "${status}" -eq 0 ]
  grep -q -- "--repo forkni/claude-git-workflow" "${MOCK_BIN_DIR}/gh.log"
  grep -q -- "--head development " "${MOCK_BIN_DIR}/gh.log"
  [[ "${output}" != *"CI gate: CGW_REMOTE="* ]]
}

@test "cross-repo: the same branch name on both sides is allowed (fork main -> upstream main)" {
  install_mock_gh
  _add_fake_upstream
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  git -C "${TEST_REPO_DIR}" commit --quiet --allow-empty -m "fix: fork-only change"
  git -C "${TEST_REPO_DIR}" push --quiet origin main
  run _run_create_pr --base-remote upstream --source main --target main
  [ "${status}" -eq 0 ]
  grep -q -- "--repo upstream-owner/claude-git-workflow" "${MOCK_BIN_DIR}/gh.log"
  grep -q -- "--head forkni:main" "${MOCK_BIN_DIR}/gh.log"
}

@test "same repo: the same branch name on both sides is still refused" {
  install_mock_gh
  run _run_create_pr --source main --target main
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Source and target branch are the same"* ]]
}

@test "cross-repo: an upstream with a no_push pushurl resolves from its fetch url" {
  install_mock_gh
  _add_fake_upstream
  git -C "${TEST_REPO_DIR}" config remote.upstream.pushurl no_push
  run _run_create_pr --base-remote upstream
  [ "${status}" -eq 0 ]
  grep -q -- "--repo upstream-owner/claude-git-workflow" "${MOCK_BIN_DIR}/gh.log"
  grep -q -- "--head forkni:development" "${MOCK_BIN_DIR}/gh.log"
}

@test "cross-repo: a head remote whose owner does not resolve exits 1 and creates no PR" {
  install_mock_gh
  _add_fake_upstream
  # origin keeps working as a git remote but has no github.com URL.
  git -C "${TEST_REPO_DIR}" config remote.origin.url "${TEST_REMOTE_DIR}"
  run _run_create_pr --base-remote upstream
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Could not determine origin's owner/repo"* ]]
  if [ -f "${MOCK_BIN_DIR}/gh.log" ]; then
    ! grep -q "pr create" "${MOCK_BIN_DIR}/gh.log"
  fi
}

@test "cross-repo: a second remote name for the same repo is not cross-repo" {
  install_mock_gh
  git -C "${TEST_REPO_DIR}" remote add origin2 "https://github.com/forkni/claude-git-workflow.git"
  run _run_create_pr --base-remote origin2
  [ "${status}" -eq 0 ]
  grep -q -- "--repo forkni/claude-git-workflow" "${MOCK_BIN_DIR}/gh.log"
  grep -q -- "--head development " "${MOCK_BIN_DIR}/gh.log"
  [[ "${output}" != *"CI gate: CGW_REMOTE="* ]]
}

@test "cross-repo: a second remote name for the same repo still refuses the same branch name" {
  install_mock_gh
  git -C "${TEST_REPO_DIR}" remote add origin2 "https://github.com/forkni/claude-git-workflow.git"
  run _run_create_pr --base-remote origin2 --source main --target main
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Source and target branch are the same"* ]]
}

@test "cross-repo: a fork and base repo with the same owner are refused" {
  install_mock_gh
  _add_fake_upstream "https://github.com/forkni/tool-upstream.git"
  run _run_create_pr --base-remote upstream
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"have the same owner"* ]]
  if [ -f "${MOCK_BIN_DIR}/gh.log" ]; then
    ! grep -q "pr create" "${MOCK_BIN_DIR}/gh.log"
  fi
}

@test "a missing CGW_REMOTE is reported without blaming --base-remote" {
  install_mock_gh
  CGW_REMOTE=nosuch run _run_create_pr
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"No remote named 'nosuch'"* ]]
  [[ "${output}" != *"--base-remote:"* ]]
}

@test "cross-repo: a same-name multi-commit PR title names both owners" {
  install_mock_gh
  _add_fake_upstream
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  git -C "${TEST_REPO_DIR}" commit --quiet --allow-empty -m "fix: fork-only change 1"
  git -C "${TEST_REPO_DIR}" commit --quiet --allow-empty -m "fix: fork-only change 2"
  git -C "${TEST_REPO_DIR}" push --quiet origin main
  run _run_create_pr --base-remote upstream --source main --target main
  [ "${status}" -eq 0 ]
  grep -q -- "--title merge: forkni:main -> upstream-owner:main" "${MOCK_BIN_DIR}/gh.log"
}
