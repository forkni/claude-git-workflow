#!/usr/bin/env bats
# tests/check_runtime_skips.sh: the CI ratchet for tests that skip at run time.

bats_require_minimum_version 1.5.0

setup() {
  CHECK="${BATS_TEST_DIRNAME}/../check_runtime_skips.sh"
  export CGW_RUNTIME_SKIPS_DIR="${BATS_TEST_TMPDIR}/skips"
  mkdir -p "${CGW_RUNTIME_SKIPS_DIR}"
  printf '# a comment\n\n# ruff not installed\nlint skips without ruff\n' >"${CGW_RUNTIME_SKIPS_DIR}/core.txt"
  TAP="${BATS_TEST_TMPDIR}/out.tap"
}

@test "skips that match the baseline pass" {
  printf '1..2\nok 1 a test\nok 2 lint skips without ruff # skip ruff not installed\n' >"${TAP}"
  run "${CHECK}" core "${TAP}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PASS: 1 run-time skip(s) in the core batch"* ]]
}

@test "a new run-time skip fails and names the test and its reason" {
  printf 'ok 1 lint skips without ruff # skip ruff not installed\nok 2 types # skip mypy not installed\n' >"${TAP}"
  run --separate-stderr "${CHECK}" core "${TAP}"
  [ "${status}" -eq 1 ]
  [[ "${stderr}" == *"New run-time skip in the core batch: types (mypy not installed)"* ]]
}

@test "a listed test that ran fails until its line is removed" {
  printf 'ok 1 lint skips without ruff\n' >"${TAP}"
  run --separate-stderr "${CHECK}" core "${TAP}"
  [ "${status}" -eq 1 ]
  [[ "${stderr}" == *"Listed in tests/runtime_skips/core.txt but ran: lint skips without ruff"* ]]
}

@test "output with no TAP result lines fails instead of passing empty" {
  printf 'bats: command not found\n' >"${TAP}"
  run --separate-stderr "${CHECK}" core "${TAP}"
  [ "${status}" -eq 1 ]
  [[ "${stderr}" == *"no TAP result lines"* ]]
}

@test "--partial ignores a listed test that a shard did not run, but not one it ran" {
  printf 'ok 1 a test in this shard\n' >"${TAP}"
  run "${CHECK}" --partial core "${TAP}"
  [ "${status}" -eq 0 ]
  printf 'ok 1 lint skips without ruff\n' >"${TAP}"
  run --separate-stderr "${CHECK}" --partial core "${TAP}"
  [ "${status}" -eq 1 ]
  [[ "${stderr}" == *"but ran: lint skips without ruff"* ]]
  printf 'ok 1 types # skip mypy not installed\n' >"${TAP}"
  run --separate-stderr "${CHECK}" --partial core "${TAP}"
  [ "${status}" -eq 1 ]
  [[ "${stderr}" == *"New run-time skip in the core batch: types"* ]]
}

@test "a batch with no baseline file fails" {
  printf 'ok 1 a test\n' >"${TAP}"
  run --separate-stderr "${CHECK}" slow "${TAP}"
  [ "${status}" -eq 1 ]
  [[ "${stderr}" == *"no baseline for batch 'slow'"* ]]
}

@test "the committed baselines exist for the core and fast batches" {
  local dir="${BATS_TEST_DIRNAME}/../runtime_skips"
  [ -f "${dir}/core.txt" ]
  [ -f "${dir}/fast.txt" ]
}
