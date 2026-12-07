#!/usr/bin/env bats
# tests/integration/stash_work.bats - Integration tests for stash_work.sh
# Runs: bats tests/integration/stash_work.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

setup() {
  create_test_repo
  setup_mock_bin
  install_mock_lint
  git -C "${TEST_REPO_DIR}" checkout --quiet development
}

teardown() {
  cleanup_test_repo
}

# ── no command ────────────────────────────────────────────────────────────────

@test "no command shows usage and exits 0" {
  run run_script stash_work.sh
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Usage:"* ]] || [[ "${output}" == *"push"* ]]
}

@test "unknown command exits 1" {
  run run_script stash_work.sh frobnicate
  [ "${status}" -eq 1 ]
}

# ── push ──────────────────────────────────────────────────────────────────────

@test "push stashes uncommitted changes" {
  echo "wip" > "${TEST_REPO_DIR}/wip.txt"
  git -C "${TEST_REPO_DIR}" add wip.txt

  run run_script stash_work.sh push "wip: test stash"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Stash created"* ]] || [[ "${output}" == *"created"* ]]
  # Working tree is clean
  git -C "${TEST_REPO_DIR}" diff --quiet
  git -C "${TEST_REPO_DIR}" diff --cached --quiet
}

@test "push stashes untracked files by default" {
  echo "untracked" > "${TEST_REPO_DIR}/untracked.txt"

  run run_script stash_work.sh push "wip: untracked"
  [ "${status}" -eq 0 ]
  # Untracked file is gone from working tree (stashed)
  [ ! -f "${TEST_REPO_DIR}/untracked.txt" ]
}

@test "push on clean tree exits 0 with informational message" {
  run run_script stash_work.sh push
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"clean"* ]] || [[ "${output}" == *"Nothing to stash"* ]]
}

# ── pop ───────────────────────────────────────────────────────────────────────

@test "pop restores stashed changes" {
  echo "popped" > "${TEST_REPO_DIR}/popped.txt"
  git -C "${TEST_REPO_DIR}" add popped.txt
  run_script stash_work.sh push "wip: to pop"

  run run_script stash_work.sh pop
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/popped.txt" ]
}

@test "pop with no stashes exits 0 gracefully" {
  run run_script stash_work.sh pop
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"No stashes"* ]] || [[ "${output}" == *"no stash"* ]]
}

# ── list ──────────────────────────────────────────────────────────────────────

@test "list shows stashes when present" {
  echo "listed" > "${TEST_REPO_DIR}/listed.txt"
  git -C "${TEST_REPO_DIR}" add listed.txt
  run_script stash_work.sh push "wip: listed"

  run run_script stash_work.sh list
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"stash"* ]]
}

@test "list exits 0 when no stashes" {
  run run_script stash_work.sh list
  [ "${status}" -eq 0 ]
}

# ── drop ──────────────────────────────────────────────────────────────────────

@test "drop removes a specific stash non-interactively" {
  echo "drop-me" > "${TEST_REPO_DIR}/drop.txt"
  git -C "${TEST_REPO_DIR}" add drop.txt
  run_script stash_work.sh push "wip: to drop"

  # Verify stash exists
  stash_ref="$(git -C "${TEST_REPO_DIR}" stash list | head -1 | cut -d: -f1)"
  run run_script stash_work.sh drop "${stash_ref}" --yes
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"dropped"* ]] || [[ "${output}" == *"Dropped"* ]]
  # Stash list should now be empty
  [[ -z "$(git -C "${TEST_REPO_DIR}" stash list)" ]]
}

@test "drop without a stash name refuses in a non-interactive run and keeps every stash" {
  echo "keep-me" > "${TEST_REPO_DIR}/keep.txt"
  git -C "${TEST_REPO_DIR}" add keep.txt
  run_script stash_work.sh push "wip: keep"

  run --separate-stderr run_script stash_work.sh drop --yes
  [ "${status}" -eq 1 ]
  [[ "${stderr}" == *"drop needs the stash name in a non-interactive run"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" stash list | wc -l)" -eq 1 ]
}

@test "drop exits 0 when no stashes" {
  run run_script stash_work.sh drop "stash@{0}" --yes
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"No stashes"* ]] || [[ "${output}" == *"no stash"* ]]
}

# ── clear ─────────────────────────────────────────────────────────────────────

@test "clear removes all stashes non-interactively" {
  # Create two stashes
  for i in 1 2; do
    echo "clear-${i}" > "${TEST_REPO_DIR}/clear${i}.txt"
    git -C "${TEST_REPO_DIR}" add "clear${i}.txt"
    run_script stash_work.sh push "wip: clear test ${i}"
  done

  run run_script stash_work.sh clear --yes
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"cleared"* ]] || [[ "${output}" == *"Cleared"* ]]
  [[ -z "$(git -C "${TEST_REPO_DIR}" stash list)" ]]
}

@test "clear exits 0 when no stashes" {
  run run_script stash_work.sh clear --yes
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"No stashes"* ]] || [[ "${output}" == *"no stash"* ]]
}

# ── pop refused without conflicts ────────────────────────────────────────────
# git refuses to pop over a local change to the same file: nothing is applied
# and the stash is the only copy of the work, so "git stash drop" advice loses it.

@test "pop refused by a local change keeps the stash and never advises drop" {
  echo "stashed edit" >> "${TEST_REPO_DIR}/README.md"
  git -C "${TEST_REPO_DIR}" stash push --quiet -m "precious"
  echo "conflicting local edit" >> "${TEST_REPO_DIR}/README.md"

  run run_script stash_work.sh pop
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"not applied"* ]]
  [[ "${output}" != *"git stash drop"* ]]
  [[ "${output}" != *"conflicts may need"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" stash list | grep -c precious)" -eq 1 ]
}

@test "pop with real conflicts still advises resolve then drop" {
  echo "stashed edit" >> "${TEST_REPO_DIR}/README.md"
  git -C "${TEST_REPO_DIR}" stash push --quiet -m "precious"
  echo "committed edit" >> "${TEST_REPO_DIR}/README.md"
  git -C "${TEST_REPO_DIR}" commit --quiet -am "docs: committed edit"

  run run_script stash_work.sh pop
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"git stash drop"* ]]
}

# A staged-new file deleted in the work tree shows as "AD": not a conflict. A pop refused
# beside it must still be reported as refused, never with "git stash drop" advice.
@test "pop refused beside an added-then-deleted file never advises drop" {
  echo "stashed edit" >> "${TEST_REPO_DIR}/README.md"
  git -C "${TEST_REPO_DIR}" stash push --quiet -m "precious"
  echo "new" > "${TEST_REPO_DIR}/added.txt"
  git -C "${TEST_REPO_DIR}" add added.txt
  rm "${TEST_REPO_DIR}/added.txt"
  echo "conflicting local edit" >> "${TEST_REPO_DIR}/README.md"

  run run_script stash_work.sh pop
  [ "${status}" -eq 1 ]
  [[ "${output}" != *"git stash drop"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" stash list | grep -c precious)" -eq 1 ]
}

# A -u stash whose untracked file already exists: git applies the tracked changes, then
# fails on the untracked file. Part of the stash is applied -- never "not applied".
@test "pop that stops part-way is reported as partly applied, not refused" {
  echo "stashed edit" >> "${TEST_REPO_DIR}/README.md"
  echo "stashed untracked" > "${TEST_REPO_DIR}/extra.txt"
  git -C "${TEST_REPO_DIR}" stash push --quiet -u -m "precious"
  echo "other untracked" > "${TEST_REPO_DIR}/extra.txt"

  run run_script stash_work.sh pop
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"stopped part-way"* ]]
  [[ "${output}" != *"was not applied"* ]]
  [[ "${output}" != *"git stash drop"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" stash list | grep -c precious)" -eq 1 ]
}

@test "pop refused after a finished rerere merge never advises drop" {
  # A conflicted merge resolved and committed with rerere on leaves an empty
  # MERGE_RR (git 2.50), and only a branch switch removes it. That leftover must
  # not make a refused pop look like a conflict.
  git -C "${TEST_REPO_DIR}" config rerere.enabled true
  git -C "${TEST_REPO_DIR}" checkout --quiet -b rr-side development
  printf 'side\n' >"${TEST_REPO_DIR}/rr.txt"
  git -C "${TEST_REPO_DIR}" add rr.txt
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet -m "test: rr side"
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  printf 'dev\n' >"${TEST_REPO_DIR}/rr.txt"
  git -C "${TEST_REPO_DIR}" add rr.txt
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet -m "test: rr dev"
  run git -C "${TEST_REPO_DIR}" merge rr-side
  printf 'resolved\n' >"${TEST_REPO_DIR}/rr.txt"
  git -C "${TEST_REPO_DIR}" add rr.txt
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet --no-edit
  [ -f "$(git -C "${TEST_REPO_DIR}" rev-parse --absolute-git-dir)/MERGE_RR" ]

  echo "stashed edit" >> "${TEST_REPO_DIR}/README.md"
  git -C "${TEST_REPO_DIR}" stash push --quiet -m "precious"
  echo "conflicting local edit" >> "${TEST_REPO_DIR}/README.md"

  run run_script stash_work.sh pop
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"not applied"* ]]
  [[ "${output}" != *"git stash drop"* ]]
  [ "$(git -C "${TEST_REPO_DIR}" stash list | grep -c precious)" -eq 1 ]
}
