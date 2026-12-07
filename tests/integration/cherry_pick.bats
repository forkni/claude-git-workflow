#!/usr/bin/env bats
# tests/integration/cherry_pick.bats - Integration tests for cherry_pick_commits.sh
# Runs: bats tests/integration/cherry_pick.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

setup() {
  create_test_repo_with_remote
  setup_mock_bin
  install_mock_lint
  # Start on development — which has one unique commit ("feat: dev commit") over main
  git -C "${TEST_REPO_DIR}" checkout --quiet development
}

teardown() {
  cleanup_test_repo
}

# ── --non-interactive requires --commit ───────────────────────────────────────

@test "--non-interactive without --commit exits 1" {
  run run_script cherry_pick_commits.sh --non-interactive
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"--commit"* ]] || [[ "${output}" == *"required"* ]]
}

# ── --dry-run ─────────────────────────────────────────────────────────────────

@test "--dry-run shows commit details without cherry-picking" {
  local dev_commit
  dev_commit=$(git -C "${TEST_REPO_DIR}" log development --oneline -1 | awk '{print $1}')

  run run_script cherry_pick_commits.sh --commit "${dev_commit}" --dry-run --non-interactive
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"ry run"* ]] || [[ "${output}" == *"DRY"* ]] || [[ "${output}" == *"Dry"* ]]
  # We should still be on development (or main — no actual cherry-pick)
}

# ── successful cherry-pick ────────────────────────────────────────────────────

@test "--commit <hash> --non-interactive cherry-picks commit to target branch" {
  # Get the unique dev commit hash
  local dev_commit
  dev_commit=$(git -C "${TEST_REPO_DIR}" log development --oneline --no-merges \
    | grep -v "$(git -C "${TEST_REPO_DIR}" log main --oneline | head -1 | awk '{print $1}')" \
    | head -1 | awk '{print $1}')

  run run_script cherry_pick_commits.sh --commit "${dev_commit}" --non-interactive
  [ "${status}" -eq 0 ]

  # Commit should now be on main
  git -C "${TEST_REPO_DIR}" log main --oneline | grep -q "dev commit"
}

@test "cherry-pick creates a backup tag" {
  local dev_commit
  dev_commit=$(git -C "${TEST_REPO_DIR}" log development --oneline -1 | awk '{print $1}')

  run_script cherry_pick_commits.sh --commit "${dev_commit}" --non-interactive || true

  git -C "${TEST_REPO_DIR}" tag | grep -q "^pre-cherry-pick-"
}

# ── invalid commit hash ───────────────────────────────────────────────────────

@test "invalid commit hash exits 1" {
  run run_script cherry_pick_commits.sh --commit "deadbeef1234567890" --non-interactive
  [ "${status}" -eq 1 ]
}

# ── Conflict resolution: UU (drift-parity with merge) ────────────────────────

@test "UU conflict: cherry-pick exits 1 with same content-conflict message as merge" {
  # development modifies conflict.txt; main also independently changed the same line
  git -C "${TEST_REPO_DIR}" checkout main
  printf 'original line\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add conflict.txt"

  git -C "${TEST_REPO_DIR}" checkout development
  git -C "${TEST_REPO_DIR}" merge main --quiet --no-ff -m "chore: sync conflict.txt"
  printf 'dev modified line\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev modifies conflict.txt"
  local pick_commit
  pick_commit=$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)

  git -C "${TEST_REPO_DIR}" checkout main
  printf 'main modified line\n' > "${TEST_REPO_DIR}/conflict.txt"
  git -C "${TEST_REPO_DIR}" add conflict.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "fix: main modifies conflict.txt"

  git -C "${TEST_REPO_DIR}" checkout development
  run run_script cherry_pick_commits.sh --commit "${pick_commit}" --non-interactive
  [ "${status}" -eq 1 ]
  # Must use the same per-category message as merge_with_validation.sh (drift fix)
  [[ "${output}" == *"Content conflicts require manual resolution"* ]]
}

# ── Conflict resolution: DU (halt by default; opt-in text auto-resolve) ──────

# Build a DU conflict: main deletes shared.txt, the picked commit modifies it.
# Echoes the commit to pick. $1 = printf format for the modified content.
_seed_du_pick() {
  local dev_content="${1:-shared content\ndev added\n}"
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  printf 'shared content\n' > "${TEST_REPO_DIR}/shared.txt"
  git -C "${TEST_REPO_DIR}" add shared.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: add shared.txt"

  git -C "${TEST_REPO_DIR}" checkout --quiet development
  git -C "${TEST_REPO_DIR}" merge main --quiet --no-ff -m "chore: sync shared.txt"
  printf "${dev_content}" > "${TEST_REPO_DIR}/shared.txt"
  git -C "${TEST_REPO_DIR}" add shared.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev modifies shared.txt"
  local pick_commit
  pick_commit=$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)

  git -C "${TEST_REPO_DIR}" checkout --quiet main
  git -C "${TEST_REPO_DIR}" rm shared.txt --quiet
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: main deletes shared.txt"

  git -C "${TEST_REPO_DIR}" checkout --quiet development
  echo "${pick_commit}"
}

@test "DU conflict: cherry-pick halts by default and names the file and both choices" {
  local pick_commit
  pick_commit=$(_seed_du_pick)
  run run_script cherry_pick_commits.sh --commit "${pick_commit}" --non-interactive
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Modify/delete conflicts require manual resolution"* ]]
  [[ "${output}" == *"shared.txt"* ]]
  [[ "${output}" == *"git rm <file>"* ]]
  [[ "${output}" == *"--continue"* ]]
  [[ "${output}" != *"Auto-resolved"* ]]
}

@test "DU conflict: cherry-pick with CGW_AUTO_RESOLVE_MODIFY_DELETE=1 auto-resolves a text file" {
  local pick_commit
  pick_commit=$(_seed_du_pick)
  CGW_AUTO_RESOLVE_MODIFY_DELETE=1 run run_script cherry_pick_commits.sh --commit "${pick_commit}" --non-interactive
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"--continue"* ]]
  [[ "${output}" == *"Auto-resolved"* ]] || [[ "${output}" == *"auto-resolved"* ]]
}

@test "DU conflict: cherry-pick with the opt-in still halts on a binary (NUL) file" {
  local pick_commit
  pick_commit=$(_seed_du_pick 'bin\0ary\n')
  CGW_AUTO_RESOLVE_MODIFY_DELETE=1 run run_script cherry_pick_commits.sh --commit "${pick_commit}" --non-interactive
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Modify/delete conflicts require manual resolution"* ]]
}

# ── local-only file guard (C1) ────────────────────────────────────────────────

# Commit a local-only file (default CGW_LOCAL_FILES: .claude/) on development
# and echo its hash.
_commit_local_file_on_dev() {
  mkdir -p "${TEST_REPO_DIR}/.claude"
  echo '{}' > "${TEST_REPO_DIR}/.claude/settings.local.json"
  # -f: a global gitignore may block this path on some machines (see
  # check_local_files.bats precedent) -- this helper deliberately seeds a
  # "leaked" local-only file, so forcing past ignore rules is correct here.
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null add -f .claude/settings.local.json
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet -m "chore: local file commit"
  git -C "${TEST_REPO_DIR}" rev-parse HEAD
}

@test "cherry-pick aborts when the commit carries a local-only file" {
  local bad_commit
  bad_commit=$(_commit_local_file_on_dev)
  run run_script cherry_pick_commits.sh --commit "${bad_commit}" --non-interactive
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"local-only file"* ]]
}

@test "cherry-pick proceeds with CGW_ALLOW_LOCAL_FILES_IN_MERGE=1 despite local-only file" {
  local bad_commit
  bad_commit=$(_commit_local_file_on_dev)
  CGW_ALLOW_LOCAL_FILES_IN_MERGE=1 run run_script cherry_pick_commits.sh --commit "${bad_commit}" --non-interactive
  [ "${status}" -eq 0 ]
}

@test "cherry-pick aborts cleanly when commit is already applied on target branch (Obs 8)" {
  local dev_commit
  dev_commit=$(git -C "${TEST_REPO_DIR}" log development --oneline -1 | awk '{print $1}')

  run run_script cherry_pick_commits.sh --commit "${dev_commit}" --non-interactive
  [ "${status}" -eq 0 ]

  # Switch back to development to attempt cherry-picking to main again
  git -C "${TEST_REPO_DIR}" checkout development

  # Cherry-picking the same commit again produces no changes on main
  run run_script cherry_pick_commits.sh --commit "${dev_commit}" --non-interactive
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"produces no changes"* ]] || [[ "${output}" == *"already applied"* ]]

  # Must not leave repo in cherry-pick state and must return to original branch
  [ ! -f "${TEST_REPO_DIR}/.git/CHERRY_PICK_HEAD" ]
  local current_branch
  current_branch=$(git -C "${TEST_REPO_DIR}" branch --show-current)
  [ "${current_branch}" = "development" ]
}


# ── origin trailer (-x) ───────────────────────────────────────────────────────

# Commit two files on development; echoes the commit's full SHA.
_commit_two_files_on_dev() {
  echo "one" >"${TEST_REPO_DIR}/pick_one.txt"
  echo "two" >"${TEST_REPO_DIR}/pick_two.txt"
  git -C "${TEST_REPO_DIR}" add pick_one.txt pick_two.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: add two files"
  git -C "${TEST_REPO_DIR}" rev-parse HEAD
}

@test "full pick records the source commit with a -x trailer" {
  local sha
  sha=$(_commit_two_files_on_dev)
  run run_script cherry_pick_commits.sh --commit "${sha}" --non-interactive
  [ "${status}" -eq 0 ]
  git -C "${TEST_REPO_DIR}" log main -1 --format=%B | grep -qF "(cherry picked from commit ${sha})"
}

@test "--no-x omits the origin trailer" {
  local sha
  sha=$(_commit_two_files_on_dev)
  run run_script cherry_pick_commits.sh --commit "${sha}" --no-x --non-interactive
  [ "${status}" -eq 0 ]
  local msg
  msg=$(git -C "${TEST_REPO_DIR}" log main -1 --format=%B)
  [[ "${msg}" != *"cherry picked from commit"* ]]
}

@test "partial pick (--only) records the origin trailer and the only-note" {
  local sha
  sha=$(_commit_two_files_on_dev)
  run run_script cherry_pick_commits.sh --commit "${sha}" --only pick_one.txt --non-interactive
  [ "${status}" -eq 0 ]
  local msg
  msg=$(git -C "${TEST_REPO_DIR}" log main -1 --format=%B)
  [[ "${msg}" == *"(cherry picked from commit ${sha})"* ]]
  [[ "${msg}" == *"only: pick_one.txt"* ]]
  git -C "${TEST_REPO_DIR}" show main:pick_one.txt >/dev/null
  run ! git -C "${TEST_REPO_DIR}" cat-file -e main:pick_two.txt
}

@test "partial pick with --no-x omits the origin trailer but keeps the only-note" {
  local sha
  sha=$(_commit_two_files_on_dev)
  run run_script cherry_pick_commits.sh --commit "${sha}" --only pick_one.txt --no-x --non-interactive
  [ "${status}" -eq 0 ]
  local msg
  msg=$(git -C "${TEST_REPO_DIR}" log main -1 --format=%B)
  [[ "${msg}" != *"cherry picked from commit"* ]]
  [[ "${msg}" == *"only: pick_one.txt"* ]]
}

# ── git refuses the pick without conflicts (untracked file in the way) ──────

_untracked_clash_on_main() {
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  echo "local untracked" > "${TEST_REPO_DIR}/DEV.md" # development's commit adds DEV.md
}

@test "full pick refused by an untracked file is reported as refused, not already applied" {
  local sha
  sha=$(git -C "${TEST_REPO_DIR}" rev-parse development)
  _untracked_clash_on_main

  run run_script cherry_pick_commits.sh --non-interactive --commit "${sha}" --source development --target main
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"CHERRY-PICK REFUSED"* ]]
  [[ "${output}" != *"already applied"* ]]
  [ "$(cat "${TEST_REPO_DIR}/DEV.md")" = "local untracked" ]
}

@test "partial pick refused by an untracked file is reported as refused, not conflicts" {
  local sha
  sha=$(git -C "${TEST_REPO_DIR}" rev-parse development)
  _untracked_clash_on_main

  run run_script cherry_pick_commits.sh --non-interactive --commit "${sha}" --only DEV.md --source development --target main
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"CHERRY-PICK REFUSED"* ]]
  [[ "${output}" != *"hit conflicts"* ]]
  [ "$(cat "${TEST_REPO_DIR}/DEV.md")" = "local untracked" ]
}

@test "partial pick (--only) of a root commit finds its files" {
  local one two tree sha
  one=$(echo one | git -C "${TEST_REPO_DIR}" hash-object -w --stdin)
  two=$(echo two | git -C "${TEST_REPO_DIR}" hash-object -w --stdin)
  tree=$(printf '100644 blob %s\tpick_one.txt\n100644 blob %s\tpick_two.txt\n' "${one}" "${two}" |
    git -C "${TEST_REPO_DIR}" mktree)
  sha=$(git -C "${TEST_REPO_DIR}" commit-tree -m "feat: root with two files" "${tree}")
  # The pick needs the commit on the source branch: join the unrelated root into development.
  git -C "${TEST_REPO_DIR}" merge --quiet --allow-unrelated-histories -m "chore: join root" "${sha}"

  run run_script cherry_pick_commits.sh --commit "${sha}" --only pick_one.txt --non-interactive
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"--only matched no files"* ]]
  git -C "${TEST_REPO_DIR}" show main:pick_one.txt >/dev/null
  run ! git -C "${TEST_REPO_DIR}" cat-file -e main:pick_two.txt
}

@test "partial pick (--only) refuses a merge commit with a clear reason" {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b side
  echo "side" >"${TEST_REPO_DIR}/side.txt"
  git -C "${TEST_REPO_DIR}" add side.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: add side.txt"
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  git -C "${TEST_REPO_DIR}" merge --quiet --no-ff -m "chore: merge side" side
  local sha
  sha=$(git -C "${TEST_REPO_DIR}" rev-parse HEAD)

  run run_script cherry_pick_commits.sh --commit "${sha}" --only side.txt --non-interactive
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"is a merge commit"* ]]
  [[ "${output}" != *"--only matched no files"* ]]
}
