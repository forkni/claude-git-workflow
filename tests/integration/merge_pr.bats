#!/usr/bin/env bats
# tests/integration/merge_pr.bats - Integration tests for merge_pr.sh
# Runs: bats tests/integration/merge_pr.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

setup() {
  create_test_repo_with_remote
  setup_mock_bin
  # merge_pr.sh passes gh an explicit --repo and fails closed when origin isn't a
  # resolvable github.com URL; redirect the fake URL to the local bare remote.
  local fake_url="https://github.com/forkni/claude-git-workflow.git"
  git -C "${TEST_REPO_DIR}" config remote.origin.url "${fake_url}"
  git -C "${TEST_REPO_DIR}" config "url.${TEST_REMOTE_DIR}.insteadOf" "${fake_url}"
  git -C "${TEST_REPO_DIR}" checkout development
  GH_LOG="${MOCK_BIN_DIR}/gh.log"
}

teardown() {
  cleanup_test_repo
}

_run_merge_pr() {
  (
    cd "${TEST_REPO_DIR}" || exit 1
    export SCRIPT_DIR="${CGW_PROJECT_ROOT}/scripts/git"
    export PROJECT_ROOT="${TEST_REPO_DIR}"
    export CGW_NON_INTERACTIVE=1
    bash "${CGW_PROJECT_ROOT}/scripts/git/merge_pr.sh" "$@"
  ) 2>&1
}

# ── Prerequisites ─────────────────────────────────────────────────────────────

@test "no gh CLI in PATH exits 1" {
  hide_gh
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
}

@test "gh not authenticated exits 1" {
  install_mock_gh_no_auth
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"auth"* ]] || [[ "${output}" == *"login"* ]]
}

@test "origin that is not a github.com URL exits 1 without calling gh pr merge" {
  install_mock_gh
  git -C "${TEST_REPO_DIR}" config remote.origin.url "${TEST_REMOTE_DIR}"
  git -C "${TEST_REPO_DIR}" config --unset "url.${TEST_REMOTE_DIR}.insteadOf" || true
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"explicit --repo"* ]]
  run ! grep -q "pr merge" "${GH_LOG}"
}

# ── Argument validation ───────────────────────────────────────────────────────

@test "no PR number exits 1" {
  install_mock_gh
  run _run_merge_pr
  [ "${status}" -eq 1 ]
}

@test "non-numeric PR number exits 1" {
  install_mock_gh
  run _run_merge_pr abc
  [ "${status}" -eq 1 ]
}

@test "--squash and --rebase together exits 1" {
  install_mock_gh
  run _run_merge_pr 42 --squash --rebase
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"mutually exclusive"* ]]
}

@test "--retarget of the PR being merged exits 1" {
  install_mock_gh
  run _run_merge_pr 42 --retarget 42
  [ "${status}" -eq 1 ]
}

# ── Merge method ──────────────────────────────────────────────────────────────

@test "default merges with a merge commit and an explicit --repo" {
  install_mock_gh
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  grep -q -- "pr merge 42 --repo forkni/claude-git-workflow --merge" "${GH_LOG}"
  run ! grep -q -- "--delete-branch" "${GH_LOG}"
}

@test "success prints the merge SHA and the revert hint" {
  install_mock_gh
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"abc1234def5678"* ]]
  [[ "${output}" == *"rollback_merge.sh --revert --target abc1234def5678"* ]]
}

@test "--squash non-interactive without --allow-non-merge exits 1 and does not merge" {
  install_mock_gh
  run _run_merge_pr 42 --squash
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"--allow-non-merge"* ]]
  run ! grep -q "pr merge" "${GH_LOG}"
}

@test "--squash with --allow-non-merge merges with --squash and warns" {
  install_mock_gh
  run _run_merge_pr 42 --squash --allow-non-merge
  [ "${status}" -eq 0 ]
  grep -q -- "pr merge 42 --repo forkni/claude-git-workflow --squash" "${GH_LOG}"
  [[ "${output}" == *"can't be reverted as one unit"* ]]
}

@test "--rebase with --allow-non-merge merges with --rebase" {
  install_mock_gh
  run _run_merge_pr 42 --rebase --allow-non-merge
  [ "${status}" -eq 0 ]
  grep -q -- "pr merge 42 --repo forkni/claude-git-workflow --rebase" "${GH_LOG}"
}

# ── PR state ──────────────────────────────────────────────────────────────────

@test "a PR that is not OPEN exits 1 and does not merge" {
  install_mock_gh
  MOCK_GH_PR_STATE=MERGED run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"MERGED"* ]]
  run ! grep -q "pr merge" "${GH_LOG}"
}

@test "gh pr merge failure exits 1" {
  install_mock_gh
  MOCK_GH_MERGE_EXIT=1 run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"gh pr merge failed"* ]]
}

# ── --retarget (stacked PRs) ──────────────────────────────────────────────────

@test "--retarget edits the stacked PR's base to this PR's base after the merge" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_42_BASEREFNAME=main
  export MOCK_GH_PR_43_BASEREFNAME=feature-a
  run _run_merge_pr 42 --retarget 43
  [ "${status}" -eq 0 ]
  grep -q -- "pr edit 43 --repo forkni/claude-git-workflow --base main" "${GH_LOG}"
  # merge happens before the retarget
  local merge_line edit_line
  merge_line=$(grep -n "pr merge 42" "${GH_LOG}" | head -1 | cut -d: -f1)
  edit_line=$(grep -n "pr edit 43" "${GH_LOG}" | head -1 | cut -d: -f1)
  [ "${merge_line}" -lt "${edit_line}" ]
}

@test "--retarget accepts several PRs" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_43_BASEREFNAME=feature-a
  export MOCK_GH_PR_44_BASEREFNAME=feature-a
  run _run_merge_pr 42 --retarget 43 --retarget 44
  [ "${status}" -eq 0 ]
  grep -q -- "pr edit 43 " "${GH_LOG}"
  grep -q -- "pr edit 44 " "${GH_LOG}"
}

@test "--retarget of a PR not based on this PR's head exits 1 before merging" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_43_BASEREFNAME=something-else
  run _run_merge_pr 42 --retarget 43
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"not stacked"* ]]
  run ! grep -q "pr merge" "${GH_LOG}"
  run ! grep -q "pr edit" "${GH_LOG}"
}

@test "--retarget of a PR that is not OPEN exits 1 before merging" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_43_BASEREFNAME=feature-a
  export MOCK_GH_PR_43_STATE=CLOSED
  run _run_merge_pr 42 --retarget 43
  [ "${status}" -eq 1 ]
  run ! grep -q "pr merge" "${GH_LOG}"
}

# ── --delete-branch ───────────────────────────────────────────────────────────

@test "the head branch is never deleted by default" {
  install_mock_gh
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  run ! grep -q "^gh api" "${GH_LOG}"
}

@test "--delete-branch deletes the head branch after merge and retarget" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_43_BASEREFNAME=feature-a
  run _run_merge_pr 42 --retarget 43 --delete-branch
  [ "${status}" -eq 0 ]
  grep -q -- "api --method DELETE repos/forkni/claude-git-workflow/git/refs/heads/feature-a" "${GH_LOG}"
  local edit_line del_line
  edit_line=$(grep -n "pr edit 43" "${GH_LOG}" | head -1 | cut -d: -f1)
  del_line=$(grep -n "^gh api" "${GH_LOG}" | head -1 | cut -d: -f1)
  [ "${edit_line}" -lt "${del_line}" ]
}

@test "--delete-branch deletes in the PR's head repository, not the base repository" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_HEADREPOSITORY_HEADREPOSITORYOWNER=contributor/claude-git-workflow
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 0 ]
  grep -q -- "api --method DELETE repos/contributor/claude-git-workflow/git/refs/heads/feature-a" "${GH_LOG}"
  run ! grep -q -- "repos/forkni/claude-git-workflow/git/refs/heads" "${GH_LOG}"
}

@test "--delete-branch failure makes the script exit non-zero" {
  install_mock_gh
  export MOCK_GH_API_EXIT=1
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Could not delete remote branch"* ]]
  # the merge itself still happened and is reported
  grep -q "pr merge 42" "${GH_LOG}"
}

# ── --delete-branch: the local head branch ───────────────────────────────────
# GitHub merges remotely, so the local main stays behind and `git branch -d` refuses the local
# head branch (its upstream, often origin/main, does not contain it). merge_pr.sh deletes the
# local branch itself, but only when its tip is part of the merge commit.

# _setup_remote_merge: feature-a gets one pushed commit, GitHub's merge commit lands on the
# remote main, and the local main (and origin/main) stay behind. Leaves the checkout on main.
# Sets FEATURE_SHA and MERGE_SHA and points the gh mock at them.
_setup_remote_merge() {
  local r="${TEST_REPO_DIR}" old_main
  git -C "${r}" checkout --quiet -b feature-a main
  echo a >"${r}/a.txt"
  git -C "${r}" add a.txt
  git -C "${r}" commit --quiet --no-verify -m "feat: a"
  git -C "${r}" push --quiet -u origin feature-a
  FEATURE_SHA=$(git -C "${r}" rev-parse feature-a)
  git -C "${r}" checkout --quiet main
  old_main=$(git -C "${r}" rev-parse main)
  git -C "${r}" merge --quiet --no-ff --no-edit feature-a
  git -C "${r}" push --quiet origin main
  MERGE_SHA=$(git -C "${r}" rev-parse main)
  git -C "${r}" reset --quiet --hard "${old_main}"
  git -C "${r}" update-ref refs/remotes/origin/main "${old_main}"
  # As in a real checkout: the local branch tracks origin/main, not origin/feature-a.
  git -C "${r}" branch --quiet --set-upstream-to=origin/main feature-a
  git -C "${r}" update-ref -d refs/remotes/origin/feature-a
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_HEADREFOID="${FEATURE_SHA}"
  export MOCK_GH_PR_MERGECOMMIT="${MERGE_SHA}"
}

@test "--delete-branch also deletes the local head branch that the merge commit contains" {
  install_mock_gh
  _setup_remote_merge
  # the reported symptom: git branch -d refuses it while the local main is behind
  run git -C "${TEST_REPO_DIR}" branch -d feature-a
  [ "${status}" -ne 0 ]
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Deleted local branch feature-a"* ]]
  run git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/feature-a
  [ "${status}" -ne 0 ]
}

@test "without --delete-branch the local head branch is kept" {
  install_mock_gh
  _setup_remote_merge
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/feature-a
}

@test "--delete-branch keeps a local head branch with commits the merge commit lacks" {
  install_mock_gh
  _setup_remote_merge
  git -C "${TEST_REPO_DIR}" checkout --quiet feature-a
  echo extra >"${TEST_REPO_DIR}/extra.txt"
  git -C "${TEST_REPO_DIR}" add extra.txt
  git -C "${TEST_REPO_DIR}" commit --quiet --no-verify -m "feat: unpushed extra"
  git -C "${TEST_REPO_DIR}" checkout --quiet main
  run _run_merge_pr 42 --delete-branch --allow-local-changes
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN] Kept local branch feature-a"* ]]
  git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/feature-a
}

@test "--delete-branch keeps a local head branch that is checked out in a linked worktree" {
  install_mock_gh
  _setup_remote_merge
  git -C "${TEST_REPO_DIR}" worktree add --quiet "${TEST_TMPDIR}/wt-feature-a" feature-a
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN] Kept local branch feature-a"* ]]
  git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/feature-a
}

@test "--delete-branch keeps the local branch when the merge commit cannot be found" {
  install_mock_gh
  _setup_remote_merge
  export MOCK_GH_PR_MERGECOMMIT=abc1234def5678
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN] Kept local branch feature-a"* ]]
  [[ "${output}" == *"not available locally"* ]]
  git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/feature-a
}

@test "--delete-branch never deletes a local branch of the same name from a fork PR" {
  install_mock_gh
  _setup_remote_merge
  export MOCK_GH_PR_HEADREPOSITORY_HEADREPOSITORYOWNER=contributor/claude-git-workflow
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN] Kept local branch feature-a"* ]]
  git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/feature-a
}

@test "--delete-branch never deletes a protected local branch" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=development
  # A configured repo names its source branch; the promotion PR must not delete it locally.
  export CGW_SOURCE_BRANCH=development
  MOCK_GH_PR_HEADREFOID=$(git -C "${TEST_REPO_DIR}" rev-parse origin/development)
  export MOCK_GH_PR_HEADREFOID
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN] Kept local branch development"* ]]
  [[ "${output}" == *"protected"* ]]
  git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/development
}

@test "--delete-branch without a local head branch prints no local-branch line" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"local branch"* ]]
}

@test "--dry-run --delete-branch announces the local branch cleanup and deletes nothing" {
  install_mock_gh
  _setup_remote_merge
  run _run_merge_pr 42 --delete-branch --dry-run
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Would delete local branch: feature-a"* ]]
  git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/feature-a
}

# ── NEXT: line ────────────────────────────────────────────────────────────────

# _next -- the last line of the output
_next() { printf '%s' "${lines[${#lines[@]} - 1]}"; }

# _next_step <line> <n> [args] -- run the command of step <n> of a NEXT: line exactly as printed, with
# more args, from NEXT_CWD (default: the test repo)
_next_step() {
  run_printed "${NEXT_CWD:-${TEST_REPO_DIR}}" "$(sed -E "s/^.*\(${2}\) [^:]*: //; s/ \([0-9]+\) .*$//" <<<"${1}")" "${3:-}"
}

# _conf <line>... -- the .cgw.conf of the test repo: what a call without overrides reads
_conf() { printf '%s\n' "$@" >"${TEST_REPO_DIR}/.cgw.conf"; }

# _setup_next -- a merged PR 42 (feature-a into main), with main as the configured target branch
_setup_next() {
  _setup_remote_merge
  install_wrappers "${TEST_REPO_DIR}"
  _conf 'CGW_TARGET_BRANCH="main"'
}

GATE="CI gate: ./scripts/git/verify_ci.sh --branch main"
SYNC="sync: ./scripts/git/sync_branches.sh --branch main"
CLEAN="clean up, after the sync: ./scripts/git/branch_cleanup.sh --branch feature-a"

@test "NEXT: names the CI gate, the sync, the clean-up and the step of the repo, and they work" {
  install_mock_gh
  _setup_next
  export CGW_NEXT_AFTER_MERGE=$'deploy: ./deploy.sh\nthen tell the team'
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  local next
  [[ "${output}" != *"readonly"* && "${output}" != *": line "* ]] # no shell error on the way
  next=$(_next)
  [ "${next}" == "NEXT: (1) ${GATE} (2) ${SYNC} (3) ${CLEAN} (4) deploy: ./deploy.sh then tell the team" ]
  _next_step "${next}" 1
  [[ "${output}" == *"CI: "* ]] # any verdict: the gate ran
  _next_step "${next}" 2
  [ "${status}" -eq 0 ]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse main)" == "${MERGE_SHA}" ]
  _next_step "${next}" 3 --execute
  [ "${status}" -eq 0 ]
  run ! git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/feature-a
}

@test "NEXT: the clean-up deletes the PR's own branch and no other merged one" {
  install_mock_gh
  _setup_next
  # Merged into main as well: a new branch with no commit yet, and a long-lived one that no
  # setting protects.
  git -C "${TEST_REPO_DIR}" branch --quiet new-work main
  git -C "${TEST_REPO_DIR}" branch --quiet long-lived main
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  local next
  next=$(_next)
  _next_step "${next}" 2
  _next_step "${next}" 3 --execute
  [ "${status}" -eq 0 ]
  run ! git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/feature-a
  git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/new-work
  git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/long-lived
}

@test "NEXT: the steps work from the subfolder that the script was called from" {
  install_mock_gh
  _setup_next
  local sub="${TEST_REPO_DIR}/a folder" next
  mkdir "${sub}"
  chmod -x "${TEST_REPO_DIR}"/scripts/git/*.sh # as in a clone on Linux
  run bash -c "cd '${sub}' && env -u SCRIPT_DIR -u PROJECT_ROOT CGW_NON_INTERACTIVE=1 bash ../scripts/git/merge_pr.sh 42 2>&1"
  [ "${status}" -eq 0 ]
  next=$(_next)
  [[ "${output}" == *"Undo (history-preserving): (cd "*" && bash ./scripts/git/rollback_merge.sh --revert"* || "${output}" == *"Undo (history-preserving): (cd "*" && ./scripts/git/rollback_merge.sh --revert"* ]]
  NEXT_CWD="${sub}" _next_step "${next}" 1
  [[ "${output}" == *"CI: "* ]]
  NEXT_CWD="${sub}" _next_step "${next}" 2
  [ "${status}" -eq 0 ]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse main)" == "${MERGE_SHA}" ]
  NEXT_CWD="${sub}" _next_step "${next}" 3 --execute
  [ "${status}" -eq 0 ]
  run ! git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/feature-a
}

@test "NEXT: names no branch clean-up when the PR's base is not the configured target branch" {
  install_mock_gh
  _setup_next
  # With CGW_TARGET_BRANCH=main, branch_cleanup.sh would list development too: it is merged into main.
  _conf 'CGW_TARGET_BRANCH="development"'
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [ "$(_next)" == "NEXT: (1) ${GATE} (2) ${SYNC}" ]
  rm -f "${MOCK_BIN_DIR}/merged.42" # the mock would report PR 42 as merged already
  # An override of this call only: the printed command would read development again.
  CGW_TARGET_BRANCH=main run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [ "$(_next)" == "NEXT: (1) ${GATE} (2) ${SYNC}" ]
  rm -f "${MOCK_BIN_DIR}/merged.42"
  # An override that stays (a shell profile, CI): the printed command would read development too.
  _conf 'CGW_TARGET_BRANCH="main"'
  CGW_TARGET_BRANCH=development run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [ "$(_next)" == "NEXT: (1) ${GATE} (2) ${SYNC}" ]
}

@test "NEXT: names no sync for a base branch in a worktree without the wrappers" {
  install_mock_gh
  _setup_next
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  git -C "${TEST_REPO_DIR}" worktree add --quiet "${TEST_TMPDIR}/base" main
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [ "$(_next)" == "NEXT: (1) ${GATE}" ]
  rm -f "${MOCK_BIN_DIR}/merged.42"
  install_wrappers "${TEST_TMPDIR}/base"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "$(_next)" == "NEXT: (1) ${GATE} (2) sync: (cd "*"/base && CGW_REMOTE=origin ./scripts/git/sync_branches.sh --branch main) (3) ${CLEAN}" ]]
}

@test "NEXT: names no clean-up that would find nothing: a squash, or a branch checked out in the main worktree" {
  install_mock_gh
  _setup_next
  run _run_merge_pr 42 --squash --allow-non-merge
  [ "${status}" -eq 0 ]
  [ "$(_next)" == "NEXT: (1) ${GATE} (2) ${SYNC}" ]
  rm -f "${MOCK_BIN_DIR}/merged.42" # the mock would report PR 42 as merged already
  git -C "${TEST_REPO_DIR}" checkout --quiet feature-a
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [ "$(_next)" == "NEXT: (1) ${GATE} (2) ${SYNC}" ]
}

@test "NEXT: names the worktree that has the merged branch, quoted for the shell" {
  install_mock_gh
  _setup_next
  git -C "${TEST_REPO_DIR}" worktree add --quiet "${TEST_TMPDIR}/wt feature-a" feature-a
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  local next
  next=$(_next)
  [[ "${next}" == "NEXT: (1) ${GATE} (2) ${SYNC} (3) clean up: ./scripts/git/worktree_manage.sh remove "*"/wt\\ feature-a" ]]
  _next_step "${next}" 3 --execute
  [ "${status}" -eq 0 ]
  [ ! -d "${TEST_TMPDIR}/wt feature-a" ]
}

@test "NEXT: a worktree whose folder is gone is pruned, not removed" {
  install_mock_gh
  _setup_next
  git -C "${TEST_REPO_DIR}" worktree add --quiet "${TEST_TMPDIR}/wt" feature-a
  mv "${TEST_TMPDIR}/wt" "${TEST_TMPDIR}/moved"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [ "$(_next)" == "NEXT: (1) ${GATE} (2) ${SYNC} (3) clean up: ./scripts/git/worktree_manage.sh prune" ]
}

@test "NEXT: from the PR's own worktree, the sync and the removal run in the main worktree" {
  install_mock_gh
  _setup_next
  local wt="${TEST_TMPDIR}/wt" main_dir next
  git -C "${TEST_REPO_DIR}" worktree add --quiet "${wt}" feature-a
  main_dir=$(git -C "${wt}" worktree list --porcelain | sed -n '1s/^worktree //p')
  run bash -c "cd '${wt}' && env -u SCRIPT_DIR -u PROJECT_ROOT CGW_NON_INTERACTIVE=1 bash '${TEST_REPO_DIR}/scripts/git/merge_pr.sh' 42 2>&1"
  [ "${status}" -eq 0 ]
  next=$(_next)
  # This worktree has no scripts/git: the gate is the main worktree's file.
  [[ "${next}" == "NEXT: (1) CI gate: /"*"/scripts/git/verify_ci.sh --branch main (2) sync: (cd ${main_dir} && CGW_REMOTE=origin ./scripts/git/sync_branches.sh --branch main) (3) clean up, after you leave this worktree: (cd ${main_dir} && ./scripts/git/worktree_manage.sh remove "*"/wt)" ]]
  NEXT_CWD="${wt}" _next_step "${next}" 1
  [[ "${output}" == *"CI: "* ]]
  NEXT_CWD="${wt}" _next_step "${next}" 2
  [ "${status}" -eq 0 ]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse main)" == "${MERGE_SHA}" ]
  _next_step "${next}" 3 --execute
  [ "${status}" -eq 0 ]
  [ ! -d "${wt}" ]
}

@test "NEXT: names no clean-up when the local branch is gone, is protected, or is not the merged head" {
  install_mock_gh
  _setup_next
  CGW_PROTECTED_BRANCHES="main feature-a" run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [ "$(_next)" == "NEXT: (1) ${GATE} (2) ${SYNC}" ]
  rm -f "${MOCK_BIN_DIR}/merged.42" # the mock would report PR 42 as merged already
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 0 ]
  [ "$(_next)" == "NEXT: (1) ${GATE} (2) ${SYNC}" ]
  # A local branch of the same name with another tip: a fork PR, or commits the merge lacks.
  git -C "${TEST_REPO_DIR}" branch --quiet feature-a main
  export MOCK_GH_PR_ISCROSSREPOSITORY=true
  rm -f "${MOCK_BIN_DIR}/merged.42"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [ "$(_next)" == "NEXT: (1) ${GATE} (2) ${SYNC}" ]
}

@test "NEXT: leaves out the CI gate when it is off, and the sync when there is no local base branch" {
  install_mock_gh
  _setup_next
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  git -C "${TEST_REPO_DIR}" branch --quiet -D main
  export CGW_CI_VERIFY=0 CGW_NEXT_AFTER_MERGE="deploy: ./deploy.sh"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [ "$(_next)" == "NEXT: (1) deploy: ./deploy.sh" ]
  rm -f "${MOCK_BIN_DIR}/merged.42"
  unset CGW_NEXT_AFTER_MERGE
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"NEXT:"* ]]
}

@test "NEXT: keeps a remote other than origin, and quotes the base branch" {
  install_mock_gh
  _setup_next
  git -C "${TEST_REPO_DIR}" remote rename origin up 2>/dev/null
  git -C "${TEST_REPO_DIR}" branch --quiet 'rel;x' main
  git -C "${TEST_REPO_DIR}" push --quiet up 'rel;x'
  export MOCK_GH_PR_42_BASEREFNAME='rel;x'
  CGW_REMOTE=up run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "$(_next)" == "NEXT: (1) CI gate: CGW_REMOTE=up ./scripts/git/verify_ci.sh --branch rel\\;x (2) sync: CGW_REMOTE=up ./scripts/git/sync_branches.sh --branch rel\\;x" ]]
}

@test "NEXT: names the remote only when the next call would use another one" {
  install_mock_gh
  _setup_next
  # A fork checkout: .cgw.conf names the fork, and this call merges in origin.
  _conf 'CGW_TARGET_BRANCH="main"' 'CGW_REMOTE="fork"'
  CGW_REMOTE=origin run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "$(_next)" == "NEXT: (1) CI gate: CGW_REMOTE=origin ./scripts/git/verify_ci.sh --branch main (2) sync: CGW_REMOTE=origin ./scripts/git/sync_branches.sh --branch main "* ]]
  rm -f "${MOCK_BIN_DIR}/merged.42"
  git -C "${TEST_REPO_DIR}" remote rename origin fork 2>/dev/null
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "$(_next)" == "NEXT: (1) ${GATE} (2) ${SYNC} "* ]]
}

@test "a NEXT: line that cannot be logged does not turn the merge into a failure" {
  install_mock_gh
  local real
  real=$(command -v tee)
  cat >"${MOCK_BIN_DIR}/tee" <<EOF
#!/usr/bin/env bash
in=\$(cat; echo x)
printf '%s' "\${in%x}" | "${real}" "\$@"
[[ "\${in}" != NEXT:* ]]
EOF
  chmod +x "${MOCK_BIN_DIR}/tee"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "$(_next)" == "NEXT: (1) "* ]]
}

@test "no NEXT: line for a dry run, a pending merge, or a step that failed after the merge" {
  install_mock_gh
  run _run_merge_pr 42 --dry-run
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"NEXT:"* ]]
  MOCK_GH_POSTMERGE_STATE=OPEN run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"NEXT:"* ]]
  rm -f "${MOCK_BIN_DIR}/merged.42"
  export MOCK_GH_API_EXIT=1
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -ne 0 ]
  [[ "${output}" != *"NEXT:"* ]]
}

# ── pre-merge recovery point ──────────────────────────────────────────────────

@test "a pre-merge backup tag is created at the base branch tip before merging" {
  install_mock_gh
  local base_tip
  base_tip=$(git -C "${TEST_REPO_DIR}" rev-parse origin/main)
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  local tag
  tag=$(git -C "${TEST_REPO_DIR}" tag --list 'pre-merge-*' | head -1)
  [ -n "${tag}" ]
  [ "$(git -C "${TEST_REPO_DIR}" rev-parse "${tag}")" = "${base_tip}" ]
}

@test "--dry-run creates no backup tag" {
  install_mock_gh
  run _run_merge_pr 42 --dry-run
  [ "${status}" -eq 0 ]
  [ -z "$(git -C "${TEST_REPO_DIR}" tag --list 'pre-merge-*')" ]
}

# ── --dry-run ─────────────────────────────────────────────────────────────────

@test "--dry-run validates and prints the commands but mutates nothing" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_43_BASEREFNAME=feature-a
  run _run_merge_pr 42 --retarget 43 --delete-branch --dry-run
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"DRY RUN"* ]]
  [[ "${output}" == *"Would run: gh pr merge 42"* ]]
  [[ "${output}" == *"Would run: gh pr edit 43"* ]]
  run ! grep -q "pr merge" "${GH_LOG}"
  run ! grep -q "pr edit" "${GH_LOG}"
  run ! grep -q "^gh api" "${GH_LOG}"
}

@test "--dry-run still refuses a non-OPEN PR" {
  install_mock_gh
  MOCK_GH_PR_STATE=CLOSED run _run_merge_pr 42 --dry-run
  [ "${status}" -eq 1 ]
}

# ── merge queue / auto-merge: gh returns 0 but the PR is not MERGED yet ───────

@test "a PR still not MERGED after gh pr merge is reported as pending and skips retarget/delete" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_43_BASEREFNAME=feature-a
  export MOCK_GH_POSTMERGE_STATE=OPEN
  run _run_merge_pr 42 --retarget 43 --delete-branch
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"[OK] Merged PR #42"* ]]
  [[ "${output}" == *"not merged yet"* ]]
  run ! grep -q -- "pr edit 43" "${GH_LOG}"
  run ! grep -q -- "api --method DELETE" "${GH_LOG}"
}

@test "an unfetchable base branch refuses the merge: no recovery point, no gh pr merge" {
  install_mock_gh
  git -C "${TEST_REPO_DIR}" config "url.${TEST_TMPDIR}/no-such-remote.insteadOf" "https://github.com/forkni/claude-git-workflow.git"
  git -C "${TEST_REPO_DIR}" config --unset-all "url.${TEST_REMOTE_DIR}.insteadOf"
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"refusing to merge without a recovery point"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

# ── PR checks gate ────────────────────────────────────────────────────────────

@test "failing PR checks refuse the merge: no recovery point, no gh pr merge" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"checks are not green"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "pending PR checks refuse the merge without --wait-checks" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=8
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"still pending"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "--wait-checks watches pending checks and merges when they go green" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=8
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 0 ]
  grep -q -- "pr checks 42 .*--watch" "${GH_LOG}"
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "--wait-checks refuses when the watched checks fail" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=8
  export MOCK_GH_CHECKS_WATCH_EXIT=1
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 1 ]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "--wait-checks stops the watch at CGW_PR_CHECKS_WATCH_SECONDS and names the pending checks" {
  command -v timeout >/dev/null 2>&1 || skip "no timeout command"
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=8
  export MOCK_GH_CHECKS_OUTPUT=$'lint\tpass\t25s\turl\nsecrets\tpending\t8s\turl'
  export MOCK_GH_CHECKS_WATCH_SLEEP=20
  export CGW_PR_CHECKS_WATCH_SECONDS=1
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"still pending after 1s"* ]]
  [[ "${output}" == *": secrets"* ]]
  [[ "${output}" == *"--skip-checks skips every check"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "--wait-checks merges when the checks are green at the watch limit" {
  command -v timeout >/dev/null 2>&1 || skip "no timeout command"
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=8
  export MOCK_GH_CHECKS_WATCH_SLEEP=20
  export MOCK_GH_CHECKS_AFTER_WATCH_EXIT=0
  export CGW_PR_CHECKS_WATCH_SECONDS=1
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"still pending after"* ]]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "--wait-checks refuses when a check failed at the watch limit" {
  command -v timeout >/dev/null 2>&1 || skip "no timeout command"
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=8
  export MOCK_GH_CHECKS_WATCH_SLEEP=20
  export MOCK_GH_CHECKS_AFTER_WATCH_EXIT=1
  export CGW_PR_CHECKS_WATCH_SECONDS=1
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"checks are not green"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "CGW_PR_CHECKS_WATCH_SECONDS=0 watches with no limit" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=8
  export MOCK_GH_CHECKS_WATCH_SLEEP=2
  export MOCK_GH_CHECKS_AFTER_WATCH_EXIT=0
  export CGW_PR_CHECKS_WATCH_SECONDS=0
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"up to 0s"* ]]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "--skip-checks merges despite failing checks and warns" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  run _run_merge_pr 42 --skip-checks
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"--skip-checks"* ]]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "--dry-run still refuses failing checks" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  run _run_merge_pr 42 --dry-run
  [ "${status}" -eq 1 ]
}

# ── PR head identity: checks must belong to the head being merged ────────────

# _push_feature_head -- push branch `feature` (the mock's default headRefName) to the bare
# remote with one extra commit; prints its SHA. Models "I just pushed a catch-up commit".
_push_feature_head() {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature development
  echo "catch-up" >"${TEST_REPO_DIR}/catchup.txt"
  git -C "${TEST_REPO_DIR}" add catchup.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: catch-up"
  git -C "${TEST_REPO_DIR}" push --quiet origin feature
  git -C "${TEST_REPO_DIR}" rev-parse HEAD
  git -C "${TEST_REPO_DIR}" checkout --quiet development
}

@test "refuses to merge when GitHub's PR head has not caught up with the pushed branch" {
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID=2222222222222222222222222222222222222222
  export CGW_PR_HEAD_SYNC_SECONDS=0
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"has not caught up"* ]]
  [[ "${output}" == *"${pushed:0:7}"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "--wait-checks polls until the PR head catches up with the pushed branch, then merges" {
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID=2222222222222222222222222222222222222222
  export MOCK_GH_HEAD_CATCHUP_AFTER=2
  export MOCK_GH_HEAD_CATCHUP_SHA="${pushed}"
  export CGW_PR_CHECKS_POLL_SECONDS=0
  export CGW_PR_HEAD_SYNC_SECONDS=30
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 0 ]
  grep -q -- "pr merge 42 .*--match-head-commit ${pushed}" "${GH_LOG}"
}

@test "the merge is pinned to the head commit whose checks were verified" {
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"checks passed on ${pushed:0:7}"* ]]
  grep -q -- "pr merge 42 .*--match-head-commit ${pushed}" "${GH_LOG}"
}

@test "--dry-run shows the --match-head-commit pin" {
  install_mock_gh
  run _run_merge_pr 42 --dry-run
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"--match-head-commit 1111111111111111111111111111111111111111"* ]]
}

@test "a head that moves while checks are watched refuses the merge" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=8
  export MOCK_GH_HEAD_CATCHUP_AFTER=1
  export MOCK_GH_PR_42_HEADREFOID=1111111111111111111111111111111111111111
  export MOCK_GH_HEAD_CATCHUP_SHA=3333333333333333333333333333333333333333
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"head moved"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "no checks on a freshly pushed head refuse without --wait-checks" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  export MOCK_GH_CHECKS_OUTPUT="no checks reported on the 'feature' branch"
  export MOCK_GH_PR_42_COMMITS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"has no checks on"* ]]
  [[ "${output}" == *"with --wait-checks"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "no checks on an old head merge with a no-CI warning" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  export MOCK_GH_CHECKS_OUTPUT="no checks reported on the 'feature' branch"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"treating as no CI"* ]]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "--wait-checks waits out the appear window, then merges with a no-CI warning" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  export MOCK_GH_CHECKS_OUTPUT="no checks reported on the 'feature' branch"
  export MOCK_GH_PR_42_COMMITS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  export CGW_PR_CHECKS_APPEAR_SECONDS=0
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"treating as no CI"* ]]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "no checks on an old head refuse when the repo has an active workflow" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  export MOCK_GH_CHECKS_OUTPUT="no checks reported on the 'feature' branch"
  export MOCK_GH_WORKFLOWS="CI\nDocs"
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"run on pull requests (CI,Docs)"* ]]
  [[ "${output}" != *"treating as no CI"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "--wait-checks refuses after the appear window when the repo has an active workflow" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  export MOCK_GH_CHECKS_OUTPUT="no checks reported on the 'feature' branch"
  export MOCK_GH_PR_42_COMMITS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  export MOCK_GH_WORKFLOWS="CI"
  export CGW_PR_CHECKS_APPEAR_SECONDS=0
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"CI did not register for this head"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "no checks merge when no active workflow runs on pull requests" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  export MOCK_GH_CHECKS_OUTPUT="no checks reported on the 'feature' branch"
  export MOCK_GH_WORKFLOWS="Release\nNightly"
  export MOCK_GH_WORKFLOW_YAML_Release="on:\n  push:\n    tags: ['v*']"
  export MOCK_GH_WORKFLOW_YAML_Nightly="on:\n  schedule:\n    - cron: '0 3 * * 0'\n  workflow_dispatch:"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"treating as no CI"* ]]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "no checks refuse when one of several active workflows runs on pull requests" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  export MOCK_GH_CHECKS_OUTPUT="no checks reported on the 'feature' branch"
  export MOCK_GH_WORKFLOWS="Release\nCI"
  export MOCK_GH_WORKFLOW_YAML_Release="on:\n  push:\n    tags: ['v*']"
  export MOCK_GH_WORKFLOW_YAML_CI="on:\n  pull_request:\n    branches: [main]"
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"run on pull requests (CI)"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "a pull_request mention in a comment does not count as a trigger" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  export MOCK_GH_CHECKS_OUTPUT="no checks reported on the 'feature' branch"
  export MOCK_GH_WORKFLOWS="Release"
  export MOCK_GH_WORKFLOW_YAML_Release="# not on pull_request\non:\n  push:\n    tags: ['v*']"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"treating as no CI"* ]]
}

@test "a flag-looking workflow name is passed to gh after --" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  export MOCK_GH_CHECKS_OUTPUT="no checks reported on the 'feature' branch"
  export MOCK_GH_WORKFLOWS="--web"
  export MOCK_GH_WORKFLOW_YAML___web="on:\n  push:"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  grep -q -- "workflow view --repo .* --yaml -- --web" "${GH_LOG}"
}

@test "no checks refuse when a workflow's YAML cannot be read" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  export MOCK_GH_CHECKS_OUTPUT="no checks reported on the 'feature' branch"
  export MOCK_GH_WORKFLOWS="Release"
  export MOCK_GH_WORKFLOW_VIEW_EXIT=1
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"run on pull requests (Release)"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "no checks refuse when the workflow list cannot be read" {
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=1
  export MOCK_GH_CHECKS_OUTPUT="no checks reported on the 'feature' branch"
  export MOCK_GH_WORKFLOWS_EXIT=1
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"workflow list could not be read"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

# ── stacked-PR guard: --delete-branch / --retarget-all ────────────────────────

@test "--delete-branch is refused while an open PR is stacked on the head and not retargeted" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_LIST_STACKED="43"
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Open PR(s) #43 are based on feature-a"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
  run ! grep -q -- "api --method DELETE" "${GH_LOG}"
}

@test "--retarget-all retargets every stacked PR, then deletes the head branch" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_43_BASEREFNAME=feature-a
  export MOCK_GH_PR_44_BASEREFNAME=feature-a
  export MOCK_GH_PR_LIST_STACKED="43\n44"
  run _run_merge_pr 42 --retarget-all --delete-branch
  [ "${status}" -eq 0 ]
  grep -q -- "pr list --repo forkni/claude-git-workflow --base feature-a --state open" "${GH_LOG}"
  grep -q -- "pr edit 43 .*--base main" "${GH_LOG}"
  grep -q -- "pr edit 44 .*--base main" "${GH_LOG}"
  grep -q -- "api --method DELETE repos/forkni/claude-git-workflow/git/refs/heads/feature-a" "${GH_LOG}"
}

@test "--retarget M plus --retarget-all retargets M once" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_43_BASEREFNAME=feature-a
  export MOCK_GH_PR_LIST_STACKED="43"
  run _run_merge_pr 42 --retarget 43 --retarget-all --delete-branch
  [ "${status}" -eq 0 ]
  [ "$(grep -c -- "pr edit 43" "${GH_LOG}")" -eq 1 ]
}

@test "an uncovered stacked PR without --delete-branch only warns and merges" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_LIST_STACKED="43"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN] Open PR(s) #43 stay based on feature-a"* ]]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "a failed stacked-PR listing refuses --delete-branch (fail closed)" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_LIST_EXIT=1
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 1 ]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "CRLF stacked-PR output (Windows gh.exe) still refuses --delete-branch" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_LIST_STACKED="43\r\n44\r"
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Open PR(s) #43 44 are based on feature-a"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "a non-numeric stacked-PR listing line refuses --delete-branch (fail closed)" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  export MOCK_GH_PR_LIST_STACKED="43\nnot-a-number"
  run _run_merge_pr 42 --delete-branch
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Could not list open PRs"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "a local head branch missing on the remote warns that unpushed commits were not checked" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  git -C "${TEST_REPO_DIR}" branch feature-a
  run _run_merge_pr 42 --dry-run
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Could not read origin/feature-a; unpushed local commits not checked"* ]]
}

@test "a failed stacked-PR listing without --delete-branch warns and merges" {
  install_mock_gh
  export MOCK_GH_PR_LIST_EXIT=1
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"stacked PRs not checked"* ]]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

# ── local work guard ──────────────────────────────────────────────────────────

@test "uncommitted changes on the base-branch checkout refuse the merge" {
  install_mock_gh
  export MOCK_GH_PR_42_BASEREFNAME=development
  echo "dirty" >>"${TEST_REPO_DIR}/README.md"
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"has uncommitted changes"* ]]
  [[ "${output}" == *"README.md"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "--allow-local-changes merges despite a dirty base-branch checkout" {
  install_mock_gh
  export MOCK_GH_PR_42_BASEREFNAME=development
  echo "dirty" >>"${TEST_REPO_DIR}/README.md"
  run _run_merge_pr 42 --allow-local-changes
  [ "${status}" -eq 0 ]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "a dirty checkout of an unrelated branch does not block the merge" {
  install_mock_gh
  echo "dirty" >>"${TEST_REPO_DIR}/README.md"
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "unpushed commits on the local head branch refuse the merge" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  git -C "${TEST_REPO_DIR}" branch feature-a
  git -C "${TEST_REPO_DIR}" push --quiet origin feature-a
  git -C "${TEST_REPO_DIR}" checkout --quiet feature-a
  echo "local only" >"${TEST_REPO_DIR}/local.txt"
  git -C "${TEST_REPO_DIR}" add local.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: not pushed"
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  run _run_merge_pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"has commits not on origin/feature-a"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "a local head branch that matches the remote passes the guard" {
  install_mock_gh
  export MOCK_GH_PR_42_HEADREFNAME=feature-a
  git -C "${TEST_REPO_DIR}" branch feature-a
  git -C "${TEST_REPO_DIR}" push --quiet origin feature-a
  MOCK_GH_PR_42_HEADREFOID=$(git -C "${TEST_REPO_DIR}" rev-parse feature-a)
  export MOCK_GH_PR_42_HEADREFOID
  run _run_merge_pr 42
  [ "${status}" -eq 0 ]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "--wait-checks does not use a timeout that is not GNU's (Windows timeout.exe)" {
  install_mock_gh
  printf '#!/usr/bin/env bash\necho "ERROR: Invalid syntax." >&2\nexit 1\n' >"${MOCK_BIN_DIR}/timeout"
  chmod +x "${MOCK_BIN_DIR}/timeout"
  export MOCK_GH_CHECKS_EXIT=8
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 0 ]
  grep -q -- "pr merge 42" "${GH_LOG}"
}

@test "--wait-checks keeps the watch in the foreground in an interactive run" {
  install_mock_gh
  # A GNU-looking timeout that logs its arguments and runs the command with no limit.
  printf '%s\n' '#!/usr/bin/env bash' \
    'if [[ "$1" == "--version" ]]; then echo "timeout (GNU coreutils) 9.0"; exit 0; fi' \
    "echo \"\$*\" >>\"${MOCK_BIN_DIR}/timeout.log\"" \
    'while [[ "$1" == --* ]]; do shift; done' \
    'shift' \
    'exec "$@"' >"${MOCK_BIN_DIR}/timeout"
  chmod +x "${MOCK_BIN_DIR}/timeout"
  export MOCK_GH_CHECKS_EXIT=8
  run bash -c "cd '${TEST_REPO_DIR}' && printf 'y\ny\n' |
    SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git' PROJECT_ROOT='${TEST_REPO_DIR}' CGW_NON_INTERACTIVE=0 \
      bash '${CGW_PROJECT_ROOT}/scripts/git/merge_pr.sh' 42 --wait-checks 2>&1"
  [ "${status}" -eq 0 ]
  grep -q -- "^--foreground .*gh pr checks 42" "${MOCK_BIN_DIR}/timeout.log"
}

# ── Older libraries than the script (a half-applied tooling update) ───────────

@test "merge_pr.sh refuses when a library function it calls is missing" {
  install_mock_gh
  local lib="${MOCK_BIN_DIR}/oldlib"
  mkdir -p "${lib}"
  cp -R "${CGW_PROJECT_ROOT}"/scripts/git/. "${lib}/"
  printf '\nunset -f _cgw_gnu_timeout_available\n' >>"${lib}/_common.sh"
  export MOCK_GH_CHECKS_EXIT=8
  run bash -c "cd '${TEST_REPO_DIR}' && PROJECT_ROOT='${TEST_REPO_DIR}' CGW_NON_INTERACTIVE=1 bash '${lib}/merge_pr.sh' 42 --wait-checks 2>&1"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"do not match merge_pr.sh: no _cgw_gnu_timeout_available"* ]]
  run ! grep -q -- "pr merge" "${GH_LOG}"
}

@test "--wait-checks logs the checks it reads again at the watch limit" {
  command -v timeout >/dev/null 2>&1 || skip "no timeout command"
  install_mock_gh
  export MOCK_GH_CHECKS_EXIT=8
  export MOCK_GH_CHECKS_OUTPUT=$'lint\tpass\t25s\turl\nsecrets\tpending\t8s\turl'
  export MOCK_GH_CHECKS_WATCH_SLEEP=20
  export CGW_PR_CHECKS_WATCH_SECONDS=1
  run _run_merge_pr 42 --wait-checks
  [ "${status}" -eq 1 ]
  local log
  log=$(ls -t "${TEST_REPO_DIR}"/logs/merge_pr_*.log | head -1)
  grep -q "Checks at the watch limit" "${log}"
  [ "$(grep -c $'^secrets\tpending' "${log}")" -ge 2 ]
}
