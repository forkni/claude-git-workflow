#!/usr/bin/env bats
# tests/integration/sync_downstream.bats - Integration tests for sync_downstream.sh
# Verifies: (a) one pushed chore/sync-cgw-<tag> branch per downstream repo, built from the tag
#           and not from the working tree, with no CGW_* setting of the CGW checkout leaking in;
#           (b) a missing path, a second clone of the same origin and a branch already on origin
#           are skipped; (c) a repo already current gets no branch; (d) usage errors exit 2;
#           (e) create_release.sh names the sync when CGW_SYNC_TARGETS is set.
# Runs: bats tests/integration/sync_downstream.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

setup() {
  create_test_repo_with_remote
  setup_mock_bin
  git -C "${TEST_REMOTE_DIR}" symbolic-ref HEAD refs/heads/main
  git -C "${TEST_REPO_DIR}" remote set-head origin main
  # A downstream repo carries its own Markdown rules; without them markdownlint's defaults
  # (80 columns) reject the skill copy the sync commits.
  printf '{ "default": false }\n' >"${TEST_REPO_DIR}/.markdownlint.json"
  # The guardrail registration holds this machine's absolute path; a real repo ignores it.
  printf '.agents/hooks.json\n' >"${TEST_REPO_DIR}/.gitignore"
  git -C "${TEST_REPO_DIR}" add .markdownlint.json .gitignore
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: markdownlint rules"
  git -C "${TEST_REPO_DIR}" push --quiet origin main

  # A CGW checkout made of the real tooling, tagged as a release.
  FAKE_CGW="${TEST_TMPDIR}/cgw"
  mkdir -p "${FAKE_CGW}/scripts"
  cp -R "${CGW_PROJECT_ROOT}/scripts/git" "${FAKE_CGW}/scripts/"
  cp -R "${CGW_PROJECT_ROOT}/skill" "${CGW_PROJECT_ROOT}/command" "${CGW_PROJECT_ROOT}/hooks" "${FAKE_CGW}/"
  cp "${CGW_PROJECT_ROOT}/cgw.conf.example" "${FAKE_CGW}/"
  git -C "${FAKE_CGW}" init --quiet -b main
  git -C "${FAKE_CGW}" config user.email "test@example.com"
  git -C "${FAKE_CGW}" config user.name "Test User"
  git -C "${FAKE_CGW}" config core.autocrlf false
  git -C "${FAKE_CGW}" add -A
  git -C "${FAKE_CGW}" commit --quiet -m "chore: cgw"
  git -C "${FAKE_CGW}" tag -a v9.9.9 -m "Release v9.9.9"
}

teardown() {
  cleanup_test_repo
}

# _downstream [args...]: run the fake CGW checkout's own sync_downstream.sh from inside it.
_downstream() {
  (cd "${FAKE_CGW}" && PROJECT_ROOT="${FAKE_CGW}" CGW_SOURCE_BRANCH="" bash scripts/git/sync_downstream.sh "$@")
}

@test "pushes one sync branch per repo from the tag and skips a missing path, a second clone and a pushed branch" {
  git clone --quiet "${TEST_REMOTE_DIR}" "${TEST_TMPDIR}/second-clone"
  # A working-tree edit after the tag must not reach the downstream repo.
  echo "# edited after the tag" >>"${FAKE_CGW}/scripts/git/_common.sh"
  # The CGW checkout's settings must not reach the downstream commit: with this value the
  # downstream commit_enhanced.sh would leave scripts/ out of the sync commit.
  export CGW_LOCAL_FILES="scripts/ .claude/"

  run _downstream --ref v9.9.9 "${TEST_REPO_DIR}" "${TEST_TMPDIR}/no-such-repo" "${TEST_TMPDIR}/second-clone"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *": pushed chore/sync-cgw-v9.9.9"* ]]
  [[ "${output}" == *"no-such-repo: no git repository"* ]]
  [[ "${output}" == *"second-clone: same origin as"* ]]
  [[ "${output}" == *"--source chore/sync-cgw-v9.9.9 --target main"* ]]

  local tip
  tip="$(git -C "${TEST_REMOTE_DIR}" rev-parse refs/heads/chore/sync-cgw-v9.9.9)"
  [ "$(git -C "${TEST_REMOTE_DIR}" log -1 --format=%s "${tip}")" = "chore: sync CGW git tooling" ]
  [ "$(git -C "${TEST_REMOTE_DIR}" rev-parse "${tip}^")" = "$(git -C "${TEST_REMOTE_DIR}" rev-parse refs/heads/main)" ]
  git -C "${TEST_REMOTE_DIR}" show "${tip}:scripts/git/_common.sh" >"${TEST_TMPDIR}/synced_common.sh"
  cmp -s "${TEST_TMPDIR}/synced_common.sh" "${CGW_PROJECT_ROOT}/scripts/git/_common.sh"

  # The PR text draft lists the changed files; no worktree is left behind on either side.
  local body
  body="$(sed -n 's/^  PR text draft: //p' <<<"${output}")"
  grep -qF -- "- \`scripts/git/_common.sh\`" "${body}"
  [ "$(git -C "${TEST_REPO_DIR}" worktree list | wc -l)" -eq 1 ]
  [ "$(git -C "${FAKE_CGW}" worktree list | wc -l)" -eq 1 ]

  run _downstream --ref v9.9.9 "${TEST_REPO_DIR}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"chore/sync-cgw-v9.9.9 is already on origin"* ]]
}

@test "a repo already current with the ref gets no branch" {
  run _downstream --ref v9.9.9 "${TEST_REPO_DIR}"
  [ "${status}" -eq 0 ]
  # Land the sync on main, then sync the same tree again under another tag.
  git -C "${TEST_REPO_DIR}" push --quiet --no-verify origin "refs/remotes/origin/chore/sync-cgw-v9.9.9:refs/heads/main"
  git -C "${FAKE_CGW}" tag -a v9.9.10 -m "Release v9.9.10"

  run _downstream --ref v9.9.10 "${TEST_REPO_DIR}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"already current with v9.9.10; nothing pushed"* ]]
  run ! git -C "${TEST_REMOTE_DIR}" rev-parse --verify --quiet refs/heads/chore/sync-cgw-v9.9.10
  run ! git -C "${TEST_REPO_DIR}" rev-parse --verify --quiet refs/heads/chore/sync-cgw-v9.9.10
}

@test "a repo that would track the temporary worktree path is refused and nothing is pushed" {
  git -C "${TEST_REPO_DIR}" rm --quiet .gitignore
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: track everything"
  git -C "${TEST_REPO_DIR}" push --quiet origin main

  run _downstream --ref v9.9.9 "${TEST_REPO_DIR}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"records the temporary worktree path in: .agents/hooks.json"* ]]
  [ -z "$(git -C "${TEST_REMOTE_DIR}" for-each-ref refs/heads/chore)" ]

  # A rerun names the kept worktree and the commands that clear it.
  run _downstream --ref v9.9.9 "${TEST_REPO_DIR}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"checked out in the kept worktree"* ]]
  [[ "${output}" == *"worktree remove --force"*"branch -D chore/sync-cgw-v9.9.9"* ]]
}

# GitHub's Windows runner has TEMP=C:\Users\RUNNER~1\..., and cygpath keeps that 8.3 name, while
# git prints the long one. The mocks give that pair of spellings on every system.
@test "the temporary path is found in a file that spells it another way than git does" {
  git -C "${TEST_REPO_DIR}" rm --quiet .gitignore
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: track everything"
  git -C "${TEST_REPO_DIR}" push --quiet origin main

  mkdir "${TEST_TMPDIR}/runneradmin"
  printf '#!/usr/bin/env bash\necho MINGW64_NT-10.0\n' >"${MOCK_BIN_DIR}/uname"
  cat >"${MOCK_BIN_DIR}/cygpath" <<'EOF'
#!/usr/bin/env bash
echo "${2/runneradmin/RUNNER~1}"
EOF
  chmod +x "${MOCK_BIN_DIR}/uname" "${MOCK_BIN_DIR}/cygpath"

  TMPDIR="${TEST_TMPDIR}/runneradmin" run _downstream --ref v9.9.9 "${TEST_REPO_DIR}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"records the temporary worktree path in: .agents/hooks.json"* ]]
  [ -z "$(git -C "${TEST_REMOTE_DIR}" for-each-ref refs/heads/chore)" ]
}

@test "usage errors exit 2 and change nothing" {
  run _downstream
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"No downstream repo"* ]]
  run _downstream --ref no-such-ref "${TEST_REPO_DIR}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"not a commit"* ]]
  run _downstream --bogus
  [ "${status}" -eq 2 ]
  [ -z "$(git -C "${TEST_REMOTE_DIR}" for-each-ref refs/heads/chore)" ]
}

@test "create_release.sh names the downstream sync when CGW_SYNC_TARGETS is set" {
  run env CGW_SYNC_TARGETS="${TEST_TMPDIR}/elsewhere" bash -c "cd '${TEST_REPO_DIR}' && SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git' PROJECT_ROOT='${TEST_REPO_DIR}' bash '${CGW_PROJECT_ROOT}/scripts/git/create_release.sh' v1.0.0 --push --dry-run"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Then:              ./scripts/git/sync_downstream.sh --ref 'v1.0.0'"* ]]
  run env CGW_SYNC_TARGETS="${TEST_TMPDIR}/elsewhere" bash -c "cd '${TEST_REPO_DIR}' && SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git' PROJECT_ROOT='${TEST_REPO_DIR}' bash '${CGW_PROJECT_ROOT}/scripts/git/create_release.sh' v1.0.0 --push --no-sync --dry-run"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"sync_downstream.sh"* ]]
}
