#!/usr/bin/env bats
# tests/integration/verify_ci.bats - Integration tests for verify_ci.sh (the post-push CI gate)
# Runs: bats tests/integration/verify_ci.bats
#
# gh is mocked (tests/helpers/mocks.bash): `gh run list` / `gh pr checks --json` print the
# post-jq TSV rows the script expects, and CGW_CI_TEST_SLEEP=0 makes every wait instant
# while the script's virtual clock still enforces the deadlines.

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

setup() {
  create_test_repo_with_remote
  setup_mock_bin
  # verify_ci.sh passes gh an explicit --repo resolved from origin's github.com URL;
  # redirect the fake URL to the local bare remote so git ls-remote still works.
  local fake_url="https://github.com/forkni/claude-git-workflow.git"
  git -C "${TEST_REPO_DIR}" config remote.origin.url "${fake_url}"
  git -C "${TEST_REPO_DIR}" config "url.${TEST_REMOTE_DIR}.insteadOf" "${fake_url}"
  git -C "${TEST_REPO_DIR}" checkout --quiet development
  GH_LOG="${MOCK_BIN_DIR}/gh.log"
  DEV_SHA=$(git -C "${TEST_REPO_DIR}" rev-parse development)
  export CGW_CI_TEST_SLEEP=0
}

teardown() {
  cleanup_test_repo
}

_run_verify_ci() {
  (
    cd "${TEST_REPO_DIR}" || exit 1
    export SCRIPT_DIR="${CGW_PROJECT_ROOT}/scripts/git"
    export PROJECT_ROOT="${TEST_REPO_DIR}"
    export CGW_NON_INTERACTIVE=1
    bash "${CGW_PROJECT_ROOT}/scripts/git/verify_ci.sh" "$@"
  )
}

# Post-jq rows for `gh run list`: id, workflow, event, status, conclusion, url
RUN_BP_OK='101\tBranch Protection\tpush\tcompleted\tsuccess\thttps://github.com/forkni/claude-git-workflow/actions/runs/101'
RUN_BP_BUSY='101\tBranch Protection\tpush\tin_progress\t\thttps://github.com/forkni/claude-git-workflow/actions/runs/101'
RUN_DOCS_OK='102\tDocs Validation\tpush\tcompleted\tsuccess\thttps://github.com/forkni/claude-git-workflow/actions/runs/102'
RUN_DOCS_FAIL='102\tDocs Validation\tpush\tcompleted\tfailure\thttps://github.com/forkni/claude-git-workflow/actions/runs/102'

# Post-jq rows for `gh pr checks --json`: bucket, workflow, name, link
CHECK_BP_PASS='pass\tBranch Protection\tvalidate\thttps://github.com/forkni/claude-git-workflow/actions/runs/201'
CHECK_BP_FAIL='fail\tBranch Protection\tvalidate\thttps://github.com/forkni/claude-git-workflow/actions/runs/201'
CHECK_BP_PENDING='pending\tBranch Protection\tvalidate\thttps://github.com/forkni/claude-git-workflow/actions/runs/201'
CHECK_DOCS_PASS='pass\tDocs Validation\tlint\thttps://github.com/forkni/claude-git-workflow/actions/runs/202'

# _push_feature_head -- push branch `feature` (the mock's default headRefName) to the bare
# remote with one extra commit; prints its SHA.
_push_feature_head() {
  git -C "${TEST_REPO_DIR}" checkout --quiet -b feature development
  echo "catch-up" >"${TEST_REPO_DIR}/catchup.txt"
  git -C "${TEST_REPO_DIR}" add catchup.txt
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: catch-up"
  git -C "${TEST_REPO_DIR}" push --quiet origin feature
  git -C "${TEST_REPO_DIR}" rev-parse HEAD
  git -C "${TEST_REPO_DIR}" checkout --quiet development
}

# ── Usage ─────────────────────────────────────────────────────────────────────

# A usage error exits 4, never 1: a caller that drops stderr must not read it as "CI red".
@test "neither --branch nor --pr is a usage error: exit 4 with a CI: usage error line" {
  install_mock_gh
  run --separate-stderr _run_verify_ci
  [ "${status}" -eq 4 ]
  [ "${output}" == "CI: usage error -- One of --branch <name> or --pr <N> is required" ]
  [[ "${stderr}" == *"[ERROR] One of --branch"* ]]
  [ ! -f "${GH_LOG}" ]
}

@test "--branch and --pr together is a usage error: exit 4" {
  install_mock_gh
  run --separate-stderr _run_verify_ci --branch development --pr 42
  [ "${status}" -eq 4 ]
  [[ "${output}" == "CI: usage error -- "*"mutually exclusive"* ]]
  [[ "${stderr}" == *"mutually exclusive"* ]]
}

@test "--pr, --sha, --timeout and --poll validate their values: exit 4" {
  install_mock_gh
  run --separate-stderr _run_verify_ci --pr abc
  [ "${status}" -eq 4 ]
  [[ "${output}" == "CI: usage error -- --pr requires a PR number" ]]
  run --separate-stderr _run_verify_ci --branch development --sha
  [ "${status}" -eq 4 ]
  [[ "${output}" == "CI: usage error -- --sha requires a commit"* ]]
  run --separate-stderr _run_verify_ci --branch development --timeout soon
  [ "${status}" -eq 4 ]
  [[ "${output}" == "CI: usage error -- --timeout requires"* ]]
  run --separate-stderr _run_verify_ci --branch development --poll x
  [ "${status}" -eq 4 ]
  [[ "${output}" == "CI: usage error -- --poll requires"* ]]
  run --separate-stderr _run_verify_ci --branch development --bogus
  [ "${status}" -eq 4 ]
  [[ "${output}" == "CI: usage error -- Unknown flag: --bogus" ]]
}

# Regression (2026-11-26): `--sha fb8dbbd` exited 1 -- the "red" code -- while CI was still
# running, and with 2>/dev/null the caller saw only a red verdict.
@test "--sha <short sha> is expanded to the full commit SHA" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_OK}"
  run --separate-stderr _run_verify_ci --branch development --sha "${DEV_SHA:0:7}"
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${DEV_SHA}" ]
  grep -q -- "--commit ${DEV_SHA} --branch development" "${GH_LOG}"
}

@test "--sha accepts any local commit-ish (tag, HEAD)" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_OK}"
  git -C "${TEST_REPO_DIR}" tag -a v9.9.9 -m "release v9.9.9" development
  run --separate-stderr _run_verify_ci --branch development --sha v9.9.9
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${DEV_SHA}" ]
  run --separate-stderr _run_verify_ci --branch development --sha HEAD
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${DEV_SHA}" ]
}

@test "--sha that does not resolve locally is a usage error: exit 4, gh never called" {
  install_mock_gh
  run --separate-stderr _run_verify_ci --branch development --sha abc1234
  [ "${status}" -eq 4 ]
  [[ "${output}" == "CI: usage error -- --sha abc1234 is not a local commit"* ]]
  [ ! -f "${GH_LOG}" ]
}

# ── Applicability probe (exit 3) ──────────────────────────────────────────────

@test "CGW_CI_VERIFY=0 is not applicable: exit 3 without calling gh" {
  install_mock_gh
  export CGW_CI_VERIFY=0
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 3 ]
  [ "${output}" == "CI: not applicable (CGW_CI_VERIFY=0)" ]
  [ ! -f "${GH_LOG}" ]
}

@test "an unusable gh CLI is not applicable: exit 3" {
  hide_gh # a gh that fails every call (command -v still finds it, so this is the auth path)
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 3 ]
  [[ "${output}" == "CI: not applicable (gh CLI not "* ]]
}

@test "gh present but not authenticated is not applicable: exit 3" {
  install_mock_gh_no_auth
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 3 ]
  [[ "${output}" == *"CI: not applicable (gh CLI not authenticated"* ]]
}

@test "a non-github.com remote is not applicable: exit 3" {
  install_mock_gh
  git -C "${TEST_REPO_DIR}" config remote.origin.url "${TEST_REMOTE_DIR}"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 3 ]
  [[ "${output}" == *"CI: not applicable (origin is not a github.com remote)"* ]]
}

# ── Branch mode ───────────────────────────────────────────────────────────────

@test "branch mode: all runs green exits 0 with CI: green <remote tip>" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_OK}\n${RUN_DOCS_OK}"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${DEV_SHA}" ]
  grep -q -- "run list --repo forkni/claude-git-workflow --commit ${DEV_SHA} --branch development" "${GH_LOG}"
}

@test "branch mode: --sha judges that commit instead of the remote tip" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_OK}"
  local sha=3333333333333333333333333333333333333333
  run --separate-stderr _run_verify_ci --branch development --sha "${sha}"
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${sha}" ]
  grep -q -- "--commit ${sha} --branch development" "${GH_LOG}"
}

# After create_release.sh --push the gate is run with the tag name: ls-remote lists the
# annotated tag object before its peeled ^{} commit, and the run is on the commit.
@test "branch mode: --branch <annotated tag> judges the tagged commit, not the tag object" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_OK}"
  git -C "${TEST_REPO_DIR}" tag -a v1.2.3 -m "release v1.2.3" development
  git -C "${TEST_REPO_DIR}" push --quiet origin v1.2.3
  local tag_object
  tag_object=$(git -C "${TEST_REPO_DIR}" rev-parse v1.2.3)
  [ "${tag_object}" != "${DEV_SHA}" ]
  run --separate-stderr _run_verify_ci --branch v1.2.3
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${DEV_SHA}" ]
  grep -q -- "--commit ${DEV_SHA} --branch v1.2.3" "${GH_LOG}"
}

@test "branch mode: --branch <lightweight tag> resolves to the tagged commit" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_OK}"
  git -C "${TEST_REPO_DIR}" tag v1.2.4 development
  git -C "${TEST_REPO_DIR}" push --quiet origin v1.2.4
  run --separate-stderr _run_verify_ci --branch v1.2.4
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${DEV_SHA}" ]
  grep -q -- "--commit ${DEV_SHA} --branch v1.2.4" "${GH_LOG}"
}

@test "branch mode: a failed run exits 1 with one CI: red line per failure" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_OK}\n${RUN_DOCS_FAIL}"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 1 ]
  [ "${output}" == "CI: red Docs Validation https://github.com/forkni/claude-git-workflow/actions/runs/102" ]
}

@test "branch mode: pending runs are re-listed until they complete" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_BUSY}\n${RUN_DOCS_OK}"
  export MOCK_GH_RUNS_AFTER=2
  export MOCK_GH_RUNS_LATER="${RUN_BP_OK}\n${RUN_DOCS_OK}"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${DEV_SHA}" ]
  [ "$(grep -c 'run list' "${GH_LOG}")" -ge 3 ]
}

@test "branch mode: a run still pending at the deadline is unverified: exit 2" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_BUSY}"
  export CGW_CI_TIMEOUT_SECONDS=30
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified -- timed out after "*"s with 1 run(s) still pending"* ]]
}

@test "branch mode: --timeout overrides CGW_CI_TIMEOUT_SECONDS" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_BUSY}"
  run --separate-stderr _run_verify_ci --branch development --timeout 20 --poll 10
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified -- timed out after "* ]]
}

@test "branch mode: nothing registers while workflows are active is unverified: exit 2" {
  install_mock_gh
  export MOCK_GH_WORKFLOWS="Branch Protection\nDocs Validation"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified -- no run registered on ${DEV_SHA:0:7} (development) within 30s" ]]
  grep -q 'workflow list --repo forkni/claude-git-workflow' "${GH_LOG}"
}

@test "branch mode: nothing registers and no active workflow is not applicable: exit 3" {
  install_mock_gh
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 3 ]
  [ "${output}" == "CI: no workflow triggered (no active workflow in forkni/claude-git-workflow)" ]
}

# ── No workflow runs on a push to the branch ────────────────────────────────────────────
# The test repo's default branch is main, so `feature` and `development` are plain branches.
# MOCK_GH_WORKFLOW_FILES: the workflow files on the branch. MOCK_GH_WORKFLOW_YAML_<file>: the
# YAML of one. MOCK_GH_PR_LIST_STACKED is what the mock prints for `gh pr list`: here the
# open-PR count. MOCK_GH_DYNAMIC_WORKFLOWS: paths of the workflows that GitHub runs itself.

_no_trigger_setup() {
  install_mock_gh
  export MOCK_GH_WORKFLOWS="CI\nRelease"
  export MOCK_GH_WORKFLOW_FILES="ci.yml\nrelease.yaml"
  export MOCK_GH_WORKFLOW_YAML_ci_yml="on:\n  pull_request:\n  push:\n    branches: [master, main]"
  export MOCK_GH_WORKFLOW_YAML_release_yaml="on:\n  push:\n    tags: ['v*']"
  export MOCK_GH_PR_LIST_STACKED="0"
}

# _may_run <yaml> -- 0 when the gate keeps the wait for this ci.yml (exit 2), 1 when it
# reports no trigger (exit 3); any other exit fails the test.
_may_run() {
  export MOCK_GH_WORKFLOW_FILES="ci.yml"
  export MOCK_GH_WORKFLOW_YAML_ci_yml="${1}"
  run --separate-stderr _run_verify_ci --branch development
  case "${status}" in
    2) return 0 ;;
    3) return 1 ;;
    *) echo "unexpected exit ${status} for: ${1}" && exit 1 ;;
  esac
}

@test "branch mode: no workflow runs on a push to the branch and no PR is open: exit 3 at once" {
  _no_trigger_setup
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 3 ]
  [ "${output}" == "CI: no workflow triggered (no active workflow runs on a push to development)" ]
  [[ "${stderr}" != *"waiting for GitHub to register"* ]]
  grep -q 'api -X GET repos/forkni/claude-git-workflow/contents/.github/workflows -f ref=development' "${GH_LOG}"
  grep -q 'workflow view --repo forkni/claude-git-workflow --yaml --ref development -- ci.yml' "${GH_LOG}"
  grep -q 'workflow view --repo forkni/claude-git-workflow --yaml --ref development -- release.yaml' "${GH_LOG}"
  grep -q 'pr list --repo forkni/claude-git-workflow --head development --state open' "${GH_LOG}"
}

@test "branch mode: one workflow file that a push starts keeps the wait: exit 2" {
  _no_trigger_setup
  export MOCK_GH_WORKFLOW_YAML_release_yaml="on:\n  push:\n    branches: [development]"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified -- no run registered on ${DEV_SHA:0:7} (development) within 30s" ]]
}

@test "branch mode: trigger blocks that a push to the branch does not start" {
  _no_trigger_setup
  local yaml
  for yaml in \
    "on:\n  pull_request:\n  workflow_dispatch:" \
    "'on':\n  pull_request:" \
    "on:\n  push:\n    branches:\n      - main\n      - 'release/**'  # releases\n    paths:\n      - src/**\n  pull_request:" \
    "on:\n  push:\n    tags:\n      - v*" \
    "on:\n  push:\n    branches: ['**/main']" \
    "name: push it\non:\n  pull_request:\njobs:\n  push:\n    steps:\n      - run: git push"; do
    if _may_run "${yaml}"; then
      echo "kept the wait for: ${yaml}"
      return 1
    fi
  done
}

@test "branch mode: trigger blocks that a push to the branch starts, or that the reader does not know" {
  _no_trigger_setup
  local yaml
  for yaml in \
    "on: push" \
    "on: [push, pull_request]" \
    "on:\n  push:" \
    "on:\n  push: {branches: [main]}" \
    "on:\n  push:\n    paths:\n      - src/**" \
    "on:\n  push:\n    branches-ignore: [main]" \
    "on:\n  push:\n    branches: ['!main', 'x']" \
    "on:\n  push:\n    branches: &list\n      - main" \
    "on:\n  push:\n    branches:\n      - main\n      - 'dev*'  # dev branches" \
    "on:\n  push:\n    branches:\n      - \"development\" # main dev line" \
    "on:\n  push:\n    branches: ['developments?']" \
    "on:\n  push:\n    branches: ['dev,x', main]" \
    "on:\n  push:\n    \"branches\": [development]\n    tags: [v1]" \
    "on:\n  push:\n    'branches': [development]\n    tags: [v1]" \
    "on:\n  push:\n    branches : [development]\n    tags: [v1]" \
    "on:\n  push:\n    <<: *filters\n    tags: [v1]" \
    "on:\n  create:\n  pull_request:" \
    "on: push\njobs:\n  push:\n    steps:\n      - uses: a/b@v1\n        with:\n          tags: x" \
    "jobs:\n  push:\n    with:\n      tags: x\non:\n  push:\n    branches: ['**']" \
    "on:\n\tpush:\n\t\ttags: [v1]" \
    "on:\n  push:\n    branches: ['**/development']" \
    "on:\n  push:\n    branches:\n      - *dev" \
    "on:\n  push:\n    branches: [main, *dev]"; do
    _may_run "${yaml}" || {
      echo "reported no trigger for: ${yaml}"
      return 1
    }
  done
}

@test "branch mode: the default branch, a tag, a required workflow or an explicit --sha keeps the wait" {
  _no_trigger_setup
  git -C "${TEST_REPO_DIR}" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/development
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  git -C "${TEST_REPO_DIR}" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  CGW_CI_REQUIRED_WORKFLOWS="CI" run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  run --separate-stderr _run_verify_ci --branch development --sha "${DEV_SHA}"
  [ "${status}" -eq 2 ]
  ci_ref_is_branch=1 run --separate-stderr _run_verify_ci --branch development --sha "${DEV_SHA}"
  [ "${status}" -eq 2 ]
  git -C "${TEST_REPO_DIR}" tag v9.9.9 development
  git -C "${TEST_REPO_DIR}" push --quiet origin v9.9.9
  run --separate-stderr _run_verify_ci --branch v9.9.9
  [ "${status}" -eq 2 ]
}

@test "branch mode: a workflow that GitHub runs itself keeps the wait, except Dependabot and Copilot" {
  _no_trigger_setup
  export MOCK_GH_DYNAMIC_WORKFLOWS="dynamic/dependabot/dependabot-updates\ndynamic/agents/copilot-pull-request-reviewer"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 3 ]
  export MOCK_GH_DYNAMIC_WORKFLOWS="dynamic/dependabot/dependabot-updates\ndynamic/github-code-scanning/codeql"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  export MOCK_GH_DYNAMIC_WORKFLOWS="dynamic/pages/pages-build-deployment"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
}

@test "branch mode: an open PR, no workflow file or a failed gh call keeps the wait: exit 2" {
  _no_trigger_setup
  MOCK_GH_PR_LIST_STACKED="1" run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  MOCK_GH_REPO_FORK="true" run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  MOCK_GH_WORKFLOW_FILES="" run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  MOCK_GH_WORKFLOW_VIEW_EXIT=1 run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  MOCK_GH_PR_LIST_EXIT=1 run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  MOCK_GH_API_EXIT=1 run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
}

@test "branch mode: a required workflow that never registers is unverified: exit 2" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_OK}"
  export CGW_CI_REQUIRED_WORKFLOWS="Branch Protection, Docs Validation"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified -- required workflow(s) not registered on ${DEV_SHA:0:7}: Docs Validation" ]]
}

@test "branch mode: CGW_CI_REQUIRED_WORKFLOWS judges only the listed workflows" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_OK}\n${RUN_DOCS_FAIL}"
  export CGW_CI_REQUIRED_WORKFLOWS="Branch Protection"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${DEV_SHA}" ]
}

@test "branch mode: gh run list failing is unverified: exit 2" {
  install_mock_gh
  export MOCK_GH_RUN_LIST_EXIT=1
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified -- gh run list failed"* ]]
}

@test "branch mode: an unpushed branch is unverified: exit 2" {
  install_mock_gh
  run --separate-stderr _run_verify_ci --branch no-such-branch
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified -- could not resolve origin/no-such-branch"* ]]
}

@test "branch mode: stdout carries only CI: lines, progress goes to stderr" {
  install_mock_gh
  export MOCK_GH_RUNS="${RUN_BP_OK}"
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 0 ]
  [ "$(printf '%s\n' "${output}" | grep -vc '^CI: ')" -eq 0 ]
  [[ "${stderr}" == *"[REGISTRATION]"* ]]
  [[ "${stderr}" == *"Repo: forkni/claude-git-workflow"* ]]
}

# ── PR mode ───────────────────────────────────────────────────────────────────

@test "PR mode: a head that never catches up with the pushed branch is unverified: exit 2" {
  install_mock_gh
  _push_feature_head >/dev/null
  export MOCK_GH_PR_42_HEADREFOID=2222222222222222222222222222222222222222
  export CGW_PR_HEAD_SYNC_SECONDS=2
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified -- PR #42 head 2222222 has not caught up with pushed "* ]]
  ! grep -q 'pr checks' "${GH_LOG}"
}

@test "PR mode: all checks green exits 0 with CI: green <head>" {
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export MOCK_GH_CHECKS_JSON="${CHECK_BP_PASS}\n${CHECK_DOCS_PASS}"
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${pushed}" ]
  grep -q -- "pr checks 42 --repo forkni/claude-git-workflow --json bucket,workflow,name,link" "${GH_LOG}"
}

@test "PR mode: a failed check exits 1 with a CI: red line" {
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export MOCK_GH_CHECKS_JSON="${CHECK_BP_FAIL}\n${CHECK_DOCS_PASS}"
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 1 ]
  [ "${output}" == "CI: red Branch Protection https://github.com/forkni/claude-git-workflow/actions/runs/201" ]
}

@test "PR mode: pending checks are polled until they settle" {
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export MOCK_GH_CHECKS_JSON="${CHECK_BP_PENDING}\n${CHECK_DOCS_PASS}"
  export MOCK_GH_CHECKS_JSON_AFTER=2
  export MOCK_GH_CHECKS_JSON_LATER="${CHECK_BP_PASS}\n${CHECK_DOCS_PASS}"
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${pushed}" ]
}

@test "PR mode: a head that moves mid-watch is unverified with a --sha hint: exit 2" {
  install_mock_gh
  local pushed moved=2222222222222222222222222222222222222222
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export MOCK_GH_HEAD_CATCHUP_AFTER=1
  export MOCK_GH_HEAD_CATCHUP_SHA="${moved}"
  export MOCK_GH_CHECKS_JSON="${CHECK_BP_PENDING}"
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 2 ]
  [ "${output}" == "CI: unverified -- PR #42 head moved to ${moved}; rerun with --sha ${moved}" ]
}

@test "PR mode: --sha pins the expected head (cross-repo PRs have no readable branch tip)" {
  install_mock_gh
  export MOCK_GH_PR_42_ISCROSSREPOSITORY=true
  local sha=1111111111111111111111111111111111111111 # the mock's default headRefOid
  export MOCK_GH_CHECKS_JSON="${CHECK_BP_PASS}"
  run --separate-stderr _run_verify_ci --pr 42 --sha "${sha}"
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${sha}" ]
}

@test "PR mode: a workflow that registers after another one finished is waited for" {
  # 63e56e6 (PR 120): the docs workflow finished in seconds, before the test workflow
  # registered any check. The gate judged that first set alone and printed CI: green.
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export MOCK_GH_CHECKS_JSON="${CHECK_DOCS_PASS}"
  export MOCK_GH_CHECKS_JSON_AFTER=2
  export MOCK_GH_CHECKS_JSON_LATER="${CHECK_BP_FAIL}\n${CHECK_DOCS_PASS}"
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 1 ]
  [ "${output}" == "CI: red Branch Protection https://github.com/forkni/claude-git-workflow/actions/runs/201" ]
}

@test "PR mode: a required workflow that never registers is unverified: exit 2" {
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export MOCK_GH_CHECKS_JSON="${CHECK_DOCS_PASS}"
  export CGW_CI_REQUIRED_WORKFLOWS="Branch Protection"
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified -- required workflow(s) not registered on PR #42 head ${pushed:0:7}: Branch Protection" ]]
}

@test "PR mode: checks that register a little after the push are waited for: green" {
  # Real gh fails with "no checks reported on the '<branch>' branch" until the
  # first check of a fresh head registers; that is lag, not a failed gate.
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export MOCK_GH_WORKFLOWS="Branch Protection"
  export MOCK_GH_CHECKS_JSON=""
  export MOCK_GH_CHECKS_JSON_AFTER=2
  export MOCK_GH_CHECKS_JSON_LATER="${CHECK_BP_PASS}"
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${pushed}" ]
}

@test "PR mode: no checks appearing while workflows are active is unverified: exit 2" {
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export MOCK_GH_WORKFLOWS="Branch Protection"
  export CGW_PR_CHECKS_APPEAR_SECONDS=10
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified -- no check registered on PR #42 head ${pushed:0:7} within 10s" ]]
}

@test "PR mode: an unknown PR is unverified: exit 2" {
  install_mock_gh
  export MOCK_GH_PR_99_HEADREFOID=nope
  run --separate-stderr _run_verify_ci --pr 99
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified -- could not read PR #99"* ]]
}

# ── jq filters ────────────────────────────────────────────────────────────────

@test "_CI_RUNS_JQ keeps the newest run per workflow+event, oldest id first" {
  _require_jq
  local filter
  filter=$(sed -n "s/^readonly _CI_RUNS_JQ='\(.*\)'$/\1/p" "${CGW_PROJECT_ROOT}/scripts/git/verify_ci.sh")
  [ -n "${filter}" ]
  # jq on Windows emits CRLF; the script strips \r from every gh result, so do the same here.
  run bash -c "jq -r '${filter}' '${CGW_PROJECT_ROOT}/tests/fixtures/gh_run_list.json' | tr -d '\r'"
  [ "${status}" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" == $'102\tDocs Validation\tpush\tin_progress\t\thttps://github.com/forkni/claude-git-workflow/actions/runs/102' ]
  [ "${lines[1]}" == $'103\tBranch Protection\tpull_request\tcompleted\tsuccess\thttps://github.com/forkni/claude-git-workflow/actions/runs/103' ]
  [ "${lines[2]}" == $'105\tBranch Protection\tpush\tcompleted\tsuccess\thttps://github.com/forkni/claude-git-workflow/actions/runs/105' ]
  [[ "${output}" != *"runs/101"* ]]
}

@test "_CI_CHECKS_JQ flattens gh pr checks JSON to bucket/workflow/name/link rows" {
  _require_jq
  local filter
  filter=$(sed -n "s/^readonly _CI_CHECKS_JQ='\(.*\)'$/\1/p" "${CGW_PROJECT_ROOT}/scripts/git/verify_ci.sh")
  [ -n "${filter}" ]
  run bash -c "jq -r '${filter}' <<<'[{\"bucket\":\"pass\",\"workflow\":\"Branch Protection\",\"name\":\"validate\",\"link\":\"https://x/1\",\"state\":\"SUCCESS\"}]' | tr -d '\r'"
  [ "${status}" -eq 0 ]
  [ "${output}" == $'pass\tBranch Protection\tvalidate\thttps://x/1' ]
}

# ── Older libraries than the script (a half-applied tooling update) ───────────

# _run_verify_ci_without <function> <args...> -- verify_ci.sh from a copy of scripts/git whose
# libraries lack <function>
_run_verify_ci_without() {
  local fn="${1}" lib="${MOCK_BIN_DIR}/oldlib"
  shift
  mkdir -p "${lib}"
  cp "${CGW_PROJECT_ROOT}"/scripts/git/*.sh "${lib}/"
  printf '\nunset -f %s\n' "${fn}" >>"${lib}/_common.sh"
  (
    cd "${TEST_REPO_DIR}" || exit 1
    export PROJECT_ROOT="${TEST_REPO_DIR}"
    export CGW_NON_INTERACTIVE=1
    bash "${lib}/verify_ci.sh" "$@"
  )
}

@test "older libraries without the push-trigger reader keep the wait: exit 2, not 3" {
  _no_trigger_setup
  run --separate-stderr _run_verify_ci_without cgw_workflow_may_run_on_push --branch development
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified"* ]]
}

@test "a missing library function is unverified, never not applicable: exit 2" {
  install_mock_gh
  run --separate-stderr _run_verify_ci_without cgw_require_gh --branch development
  [ "${status}" -eq 2 ]
  [ "${output}" == "CI: unverified -- scripts/git libraries do not match verify_ci.sh (no cgw_require_gh)" ]
}

@test "verify_ci.sh lists every library function it calls in _NEEDS" {
  local script="${CGW_PROJECT_ROOT}/scripts/git/verify_ci.sh" listed called
  listed=$(sed -n '/^_NEEDS=(/,/)/p' "${script}" | grep -o 'cgw_[a-z0-9_]*' | sort -u)
  # cgw_workflow_may_run_on_push is optional: without it the script only waits.
  called=$(sed '/^_NEEDS=(/,/)/d' "${script}" | grep -v '^[[:space:]]*#' |
    grep -oE '(^|[^A-Za-z0-9_])cgw_[a-z0-9_]+' | grep -o 'cgw_.*' | sort -u |
    grep -vx 'cgw_workflow_may_run_on_push')
  [ -n "${listed}" ]
  [ "${listed}" == "${called}" ]
}

@test "a failed gh workflow list is unverified, not 'no workflow triggered': exit 2" {
  install_mock_gh
  export MOCK_GH_WORKFLOWS_EXIT=1
  run --separate-stderr _run_verify_ci --branch development
  [ "${status}" -eq 2 ]
  [[ "${output}" == "CI: unverified"* ]]
}

@test "PR mode: a head that moves while the checks settle is unverified, not judged: exit 2" {
  install_mock_gh
  local pushed moved=2222222222222222222222222222222222222222
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export MOCK_GH_HEAD_CATCHUP_AFTER=1
  export MOCK_GH_HEAD_CATCHUP_SHA="${moved}"
  export MOCK_GH_CHECKS_JSON="${CHECK_DOCS_PASS}"
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 2 ]
  [ "${output}" == "CI: unverified -- PR #42 head moved to ${moved}; rerun with --sha ${moved}" ]
}

@test "PR mode: checks that disappear while settling are unverified, not green: exit 2" {
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export MOCK_GH_CHECKS_JSON="${CHECK_DOCS_PASS}"
  export MOCK_GH_CHECKS_JSON_AFTER=1
  export MOCK_GH_CHECKS_JSON_LATER=""
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 2 ]
  [ "${output}" == "CI: unverified -- checks on PR #42 head ${pushed:0:7} disappeared" ]
}

@test "PR mode: a required workflow that registers after the set settled is waited for" {
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export CGW_CI_REQUIRED_WORKFLOWS="Branch Protection"
  export MOCK_GH_CHECKS_JSON="${CHECK_DOCS_PASS}"
  export MOCK_GH_CHECKS_JSON_AFTER=7
  export MOCK_GH_CHECKS_JSON_LATER="${CHECK_BP_PASS}\n${CHECK_DOCS_PASS}"
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 0 ]
  [ "${output}" == "CI: green ${pushed}" ]
  [ "$(grep -c -- 'pr checks 42 .*--json' "${GH_LOG}")" -ge 8 ]
}

@test "PR mode: a failed check outside CGW_CI_REQUIRED_WORKFLOWS is still red" {
  install_mock_gh
  local pushed
  pushed=$(_push_feature_head)
  export MOCK_GH_PR_42_HEADREFOID="${pushed}"
  export CGW_CI_REQUIRED_WORKFLOWS="Docs Validation"
  export MOCK_GH_CHECKS_JSON="${CHECK_BP_FAIL}\n${CHECK_DOCS_PASS}"
  run --separate-stderr _run_verify_ci --pr 42
  [ "${status}" -eq 1 ]
  [[ "${output}" == "CI: red Branch Protection"* ]]
}
