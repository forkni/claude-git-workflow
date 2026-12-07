#!/usr/bin/env bats
# tests/integration/sync_branches.bats - Integration tests for sync_branches.sh
# Runs: bats tests/integration/sync_branches.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

setup() {
  create_test_repo_with_remote
  setup_mock_bin
  git -C "${TEST_REPO_DIR}" checkout development
}

teardown() {
  cleanup_test_repo
}

_run_sync() {
  bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_NON_INTERACTIVE=1
    export CGW_LINT_CMD=''
    export CGW_FORMAT_CMD=''
    bash '${CGW_PROJECT_ROOT}/scripts/git/sync_branches.sh' $*
  "
}

# Push a commit to the remote from a temporary clone, making local behind.
# Arguments:
#   $1 - branch name (default: development)
#   $2 - filename for the new commit (default: remote_change.txt)
_push_remote_commit() {
  local branch="${1:-development}"
  local filename="${2:-remote_change.txt}"
  local clone_dir="${TEST_TMPDIR}/clone_${branch}"
  git clone --quiet "${TEST_REMOTE_DIR}" "${clone_dir}"
  git -C "${clone_dir}" config user.email "test@example.com"
  git -C "${clone_dir}" config user.name "Test User"
  git -C "${clone_dir}" checkout "${branch}"
  echo "remote change" > "${clone_dir}/${filename}"
  git -C "${clone_dir}" add "${filename}"
  git -C "${clone_dir}" commit --quiet -m "feat: remote commit on ${branch}"
  git -C "${clone_dir}" push --quiet origin "${branch}"
}

# ── --help ────────────────────────────────────────────────────────────────────

@test "--help exits 0" {
  run _run_sync "--help"
  [ "${status}" -eq 0 ]
}

@test "--help output mentions new flags" {
  run _run_sync "--help"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"--dry-run"* ]]
  [[ "${output}" == *"--branch"* ]]
  [[ "${output}" == *"--prune"* ]]
}

# ── --dry-run ─────────────────────────────────────────────────────────────────

@test "--dry-run exits 0" {
  run _run_sync "--dry-run"
  [ "${status}" -eq 0 ]
}

@test "--dry-run output mentions DRY RUN" {
  run _run_sync "--dry-run"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"DRY RUN"* ]]
}

@test "--dry-run does not advance local branch when behind" {
  _push_remote_commit "development" "remote_dry.txt"

  local before
  before=$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)

  _run_sync "--dry-run" || true

  local after
  after=$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)
  [ "${before}" = "${after}" ]
}

@test "--dry-run reports commit counts" {
  _push_remote_commit "development" "remote_count.txt"

  run _run_sync "--dry-run"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"behind"* ]]
}

# ── Up-to-date ────────────────────────────────────────────────────────────────

@test "up-to-date branch reports OK" {
  run _run_sync ""
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"up-to-date"* ]] || [[ "${output}" == *"Already"* ]]
}

# ── Behind branch gets synced ─────────────────────────────────────────────────

@test "behind branch gets synced" {
  _push_remote_commit "development" "new_feature.txt"

  run _run_sync ""
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/new_feature.txt" ]
}

@test "sync reports success after pulling" {
  _push_remote_commit "development" "sync_check.txt"

  run _run_sync ""
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"SYNC SUCCESSFUL"* ]] || [[ "${output}" == *"synced successfully"* ]]
}

# ── --all ─────────────────────────────────────────────────────────────────────

@test "--all syncs both branches and mentions both in output" {
  run _run_sync "--all"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"development"* ]]
  [[ "${output}" == *"main"* ]]
}

@test "--all returns to original branch after syncing" {
  git -C "${TEST_REPO_DIR}" checkout development

  _run_sync "--all"

  local current
  current=$(git -C "${TEST_REPO_DIR}" branch --show-current)
  [ "${current}" = "development" ]
}

# ── --branch <name> ───────────────────────────────────────────────────────────

@test "--branch main syncs only main" {
  run _run_sync "--branch main"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"main"* ]]
}

@test "--branch nonexistent-branch is skipped gracefully" {
  run _run_sync "--branch nonexistent-branch"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"skipping"* ]] || [[ "${output}" == *"does not exist"* ]]
}

@test "--branch local-only skips when no remote tracking" {
  git -C "${TEST_REPO_DIR}" checkout -b local-only
  git -C "${TEST_REPO_DIR}" checkout development

  run _run_sync "--branch local-only"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"skipping"* ]] || [[ "${output}" == *"No remote"* ]]
}

@test "--branch returns to original branch" {
  git -C "${TEST_REPO_DIR}" checkout development

  _run_sync "--branch main"

  local current
  current=$(git -C "${TEST_REPO_DIR}" branch --show-current)
  [ "${current}" = "development" ]
}

# ── --prune ───────────────────────────────────────────────────────────────────

@test "--prune flag is accepted and exits 0" {
  run _run_sync "--prune"
  [ "${status}" -eq 0 ]
}

# ── Uncommitted changes ───────────────────────────────────────────────────────

@test "uncommitted changes trigger autostash and restore in non-interactive" {
  echo "dirty content" > "${TEST_REPO_DIR}/dirty.txt"
  git -C "${TEST_REPO_DIR}" add dirty.txt

  run _run_sync ""
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"auto-stash"* ]] || [[ "${output}" == *"Auto-stash"* ]] || [[ "${output}" == *"autostash"* ]]
  [[ "${output}" == *"restored"* ]] || [[ "${output}" == *"Restoring"* ]]
  [ -f "${TEST_REPO_DIR}/dirty.txt" ]
  [ "$(cat "${TEST_REPO_DIR}/dirty.txt")" = "dirty content" ]
}

@test "uncommitted changes are restored after rebase when branch is behind" {
  _push_remote_commit "development" "remote_file.txt"
  echo "local dirty" > "${TEST_REPO_DIR}/dirty_file.txt"
  git -C "${TEST_REPO_DIR}" add dirty_file.txt

  run _run_sync ""
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Restoring auto-stashed changes"* ]]
  [[ "${output}" == *"Auto-stashed changes restored"* ]]
  [ -f "${TEST_REPO_DIR}/dirty_file.txt" ]
  [ "$(cat "${TEST_REPO_DIR}/dirty_file.txt")" = "local dirty" ]
  [ -f "${TEST_REPO_DIR}/remote_file.txt" ]
}

@test "changes that do not restore cleanly after the sync exit 1 and keep the stash" {
  _push_remote_commit "development" "clash.txt"
  echo "local change" > "${TEST_REPO_DIR}/clash.txt"
  git -C "${TEST_REPO_DIR}" add clash.txt

  run _run_sync ""
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"[WARN] SYNC DONE -- LOCAL CHANGES NOT RESTORED CLEANLY"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" stash list | wc -l)" -eq 1 ]
  [ -f "${TEST_REPO_DIR}/clash.txt" ]
}

@test "uncommitted changes are not stashed during dry-run" {
  echo "dry run dirty" > "${TEST_REPO_DIR}/dirty_dry.txt"
  git -C "${TEST_REPO_DIR}" add dirty_dry.txt

  run _run_sync "--dry-run"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"skipping auto-stash"* ]]
  [ -f "${TEST_REPO_DIR}/dirty_dry.txt" ]
  run git -C "${TEST_REPO_DIR}" status --porcelain
  [[ "${output}" == *"A  dirty_dry.txt"* ]]
}

# ── Unknown flag ──────────────────────────────────────────────────────────────

@test "unknown flag exits non-zero" {
  run _run_sync "--unknown-flag"
  [ "${status}" -ne 0 ]
}

# ── Branch-relative ahead/behind reporting ────────────────────────────────────

@test "behind count is branch-relative when syncing from a different branch" {
  # development is 1 ahead of main (from create_test_repo_with_remote).
  # Push 1 more commit to origin/development -- making local development 1 behind.
  _push_remote_commit "development" "remote_only.txt"

  # Start on main (different from development).
  git -C "${TEST_REPO_DIR}" checkout main

  # Sync development from main -- output should say "1 behind" (dev-relative count),
  # not count commits from HEAD=main all the way to origin/development (which would be 2
  # if the behind/ahead were computed relative to HEAD=main instead of the target branch).
  run _run_sync "--branch development"
  [ "${status}" -eq 0 ]

  # The behind count reported should be 1 (the one remote commit on development).
  [[ "${output}" == *"1 behind"* ]]
}

# ── Pull strategy: protected = ff-only, others = rebase=merges (S1) ───────────

# Make a local --no-ff merge commit on <branch> (a throwaway side branch merged in).
_local_merge_on() {
  local branch="$1"
  local side="side-$$"
  git -C "${TEST_REPO_DIR}" checkout --quiet -b "${side}" "${branch}"
  echo "side" >"${TEST_REPO_DIR}/side.txt"
  git -C "${TEST_REPO_DIR}" add side.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: side work"
  git -C "${TEST_REPO_DIR}" checkout --quiet "${branch}"
  git -C "${TEST_REPO_DIR}" merge --quiet --no-ff -m "Merge side" "${side}"
  git -C "${TEST_REPO_DIR}" branch --quiet -D "${side}"
}

@test "protected branch behind remote fast-forwards" {
  _push_remote_commit "main" "remote_main.txt"
  git -C "${TEST_REPO_DIR}" checkout --quiet main

  run _run_sync "--branch main"
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/remote_main.txt" ]
  [[ "${output}" == *"synced successfully"* ]]
}

@test "protected branch diverged is refused and the local merge is left intact (S1)" {
  _push_remote_commit "main" "remote_main.txt"
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  _local_merge_on main
  local head_before
  head_before=$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)

  run _run_sync "--branch main"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"protected and has diverged"* ]]
  [[ "${output}" == *"git pull --no-rebase"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)" = "${head_before}" ]
  # HEAD is still a 2-parent merge commit.
  [ "$(git -C "${TEST_REPO_DIR}" rev-list --parents -n 1 HEAD | wc -w)" -eq 3 ]
}

@test "--dry-run on a diverged protected branch says it would refuse" {
  _push_remote_commit "main" "remote_main.txt"
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  _local_merge_on main

  run _run_sync "--dry-run --branch main"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Would REFUSE"* ]]
}

@test "non-protected branch keeps a local merge commit when rebased (S1)" {
  _push_remote_commit "development" "remote_dev.txt"
  _local_merge_on development

  run _run_sync "--branch development"
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/remote_dev.txt" ]
  [ -f "${TEST_REPO_DIR}/side.txt" ]
  # The local merge survived (rebase --rebase=merges would have flattened it otherwise).
  [ -n "$(git -C "${TEST_REPO_DIR}" log --merges --format=%s -1 --grep='Merge side')" ]
}
