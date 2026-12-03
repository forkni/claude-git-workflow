#!/usr/bin/env bats
# tests/unit/common.bats - Unit tests for _common.sh utility functions
# Runs: bats tests/unit/common.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

# ── Test setup/teardown ────────────────────────────────────────────────────────
# One repo shared across all 101 tests in this file. BATS_FILE_TMPDIR is
# auto-cleaned by Bats after teardown_file — no manual cleanup needed.
# Tests must not rename branches or hard-reset HEAD; tag/add/commit mutations
# are safe because they are either namespaced or ordered to run after any test
# that checks pre-mutation state (see audit in commit message).

setup_file() {
  # This file shares ONE repo across all tests and relies on serial ordering
  # (see header). Opt out of within-file parallelization so `bats --jobs` on CI
  # cannot race concurrent setup() rm-of-index.lock against the lock tests.
  export BATS_NO_PARALLELIZE_WITHIN_FILE=true
  setup_file_create_test_repo
}

setup() {
  cd "${TEST_REPO_DIR}"
  # ensure_no_stale_index_lock tests leave .git/index.lock on purpose (testing
  # the "refuse" path). Clear it so subsequent tests can run git commands cleanly.
  rm -f "${TEST_REPO_DIR}/.git/index.lock"
  export SCRIPT_DIR="${CGW_PROJECT_ROOT}/scripts/git"
  # shellcheck source=scripts/git/_common.sh
  source "${CGW_PROJECT_ROOT}/scripts/git/_common.sh"
  # Export PROJECT_ROOT so bats subprocess-based `run` calls can see it.
  export PROJECT_ROOT
}

# ── err() ──────────────────────────────────────────────────────────────────────

@test "err() writes [ERROR] prefix to stderr" {
  run bash -c "
    SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    err 'something went wrong' 2>/dev/null
  "
  [ "${status}" -eq 0 ]
  # Nothing on stdout (err() writes to stderr only)
  [ -z "${output}" ]
}

@test "err() message appears on stderr" {
  result=$(bash -c "
    SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    err 'test error message'
  " 2>&1)
  [[ "${result}" == *"[ERROR] test error message"* ]]
}

@test "err() supports multiple arguments" {
  result=$(bash -c "
    SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    err 'part1' 'part2' 'part3'
  " 2>&1)
  [[ "${result}" == *"[ERROR]"* ]]
  [[ "${result}" == *"part1"* ]]
}

# ── get_timestamp() ────────────────────────────────────────────────────────────

@test "get_timestamp() sets \$timestamp variable" {
  get_timestamp
  [ -n "${timestamp}" ]
}

@test "get_timestamp() format matches YYYYMMDD_HHMMSS" {
  get_timestamp
  [[ "${timestamp}" =~ ^[0-9]{8}_[0-9]{6}$ ]]
}

# ── init_logging() ────────────────────────────────────────────────────────────

@test "init_logging() creates logs/ directory" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}" init_logging "test_script"
  [ -d "${TEST_REPO_DIR}/logs" ]
}

@test "init_logging() sets \$logfile path" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}" init_logging "test_script"
  [ -n "${logfile}" ]
  [[ "${logfile}" == "${TEST_REPO_DIR}/logs/test_script_"*.log ]]
}

@test "init_logging() sets \$reportfile path" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}" init_logging "test_script"
  [ -n "${reportfile}" ]
  [[ "${reportfile}" == "${TEST_REPO_DIR}/logs/test_script_analysis_"*.log ]]
}

@test "init_logging() logfile path includes timestamp" {
  cd "${TEST_REPO_DIR}"
  init_logging "myscript"
  [[ "${logfile}" =~ myscript_[0-9]{8}_[0-9]{6}\.log$ ]]
}

# CGW_LOG_DIR moves the logs out of the project, so a linked worktree does not
# get a logs/ folder of its own.
@test "init_logging() with an absolute CGW_LOG_DIR creates it and writes nothing to logs/" {
  local root="${BATS_TEST_TMPDIR}/proj" dir="${BATS_TEST_TMPDIR}/shared/cgw logs"
  mkdir -p "${root}"
  PROJECT_ROOT="${root}" CGW_LOG_DIR="${dir}/" init_logging "test_script"
  [ -d "${dir}" ]
  [ ! -e "${root}/logs" ]
  [[ "${logfile}" == "${dir}/test_script_"*.log ]]
  [[ "${reportfile}" == "${dir}/test_script_analysis_"*.log ]]
}

@test "init_logging() takes a relative CGW_LOG_DIR from PROJECT_ROOT" {
  local root="${BATS_TEST_TMPDIR}/proj"
  mkdir -p "${root}"
  PROJECT_ROOT="${root}" CGW_LOG_DIR="../wt-logs" init_logging "test_script"
  [ -d "${BATS_TEST_TMPDIR}/wt-logs" ]
  [ ! -e "${root}/logs" ]
  [[ "${logfile}" == "${root}/../wt-logs/test_script_"*.log ]]
}

@test "cgw_log_dir: empty CGW_LOG_DIR keeps logs/ in the project root" {
  PROJECT_ROOT="/p" CGW_LOG_DIR="" run cgw_log_dir
  [ "${output}" = "/p/logs" ]
  PROJECT_ROOT="/p" CGW_LOG_DIR="C:/shared/logs" run cgw_log_dir
  [ "${output}" = "C:/shared/logs" ]
  PROJECT_ROOT="/p" CGW_LOG_DIR='D:\shared\logs' run cgw_log_dir
  [ "${output}" = 'D:\shared\logs' ]
}

@test "CGW_LOG_DIR in .cgw.conf reaches init_logging; the environment wins" {
  local root="${BATS_TEST_TMPDIR}/confproj"
  mkdir -p "${root}"
  git -C "${root}" init --quiet
  echo "CGW_LOG_DIR=\"${BATS_TEST_TMPDIR}/from-conf\"" >"${root}/.cgw.conf"
  run bash -c "
    cd '${root}'
    unset CGW_LOG_DIR PROJECT_ROOT
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    init_logging t && printf '%s\n' \"\${logfile}\"
  "
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"${BATS_TEST_TMPDIR}/from-conf/t_"*.log ]]
  [ ! -e "${root}/logs" ]
  run bash -c "
    cd '${root}'
    unset PROJECT_ROOT
    export CGW_LOG_DIR='${BATS_TEST_TMPDIR}/from-env'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    init_logging t && printf '%s\n' \"\${logfile}\"
  "
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"${BATS_TEST_TMPDIR}/from-env/t_"*.log ]]
}

@test "cgw_log_dir keeps a root folder and expands a leading ~/" {
  PROJECT_ROOT="/p" CGW_LOG_DIR="C:/" run cgw_log_dir
  [ "${output}" = "C:/" ]
  PROJECT_ROOT="/p" CGW_LOG_DIR="/" run cgw_log_dir
  [ "${output}" = "/" ]
  PROJECT_ROOT="/p" CGW_LOG_DIR="/x//" run cgw_log_dir
  [ "${output}" = "/x" ]
  HOME="/home/u" PROJECT_ROOT="/p" CGW_LOG_DIR="~/cgw-logs" run cgw_log_dir
  [ "${output}" = "/home/u/cgw-logs" ]
}

# A shared CGW_LOG_DIR serves several worktrees: two runs in the same second
# must not write the same file.
@test "init_logging() with CGW_LOG_DIR adds the PID to the file names" {
  local root="${BATS_TEST_TMPDIR}/proj" dir="${BATS_TEST_TMPDIR}/pid-logs"
  mkdir -p "${root}"
  PROJECT_ROOT="${root}" CGW_LOG_DIR="${dir}" init_logging "s"
  [[ "${logfile}" == "${dir}/s_"*"_$$.log" ]]
  [[ "${reportfile}" == "${dir}/s_analysis_"*"_$$.log" ]]
}

@test "init_logging() falls back to logs/ with a warning when CGW_LOG_DIR cannot be made" {
  local root="${BATS_TEST_TMPDIR}/proj"
  mkdir -p "${root}"
  : >"${BATS_TEST_TMPDIR}/a-file"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git' PROJECT_ROOT='${root}'
    export CGW_LOG_DIR='${BATS_TEST_TMPDIR}/a-file/sub'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    init_logging s && printf '%s\n' \"\${logfile}\"
  "
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN] cannot create CGW_LOG_DIR"* ]]
  [[ "${output}" == *"${root}/logs/s_"*.log ]]
  [ -d "${root}/logs" ]
}

# ── get_lint_exclusions() ─────────────────────────────────────────────────────

@test "get_lint_exclusions() copies CGW_LINT_EXCLUDES to RUFF_CHECK_EXCLUDE" {
  CGW_LINT_EXCLUDES="--extend-exclude logs"
  get_lint_exclusions
  [ "${RUFF_CHECK_EXCLUDE}" = "--extend-exclude logs" ]
}

@test "get_lint_exclusions() copies CGW_FORMAT_EXCLUDES to RUFF_FORMAT_EXCLUDE" {
  CGW_FORMAT_EXCLUDES="--exclude .venv"
  get_lint_exclusions
  [ "${RUFF_FORMAT_EXCLUDE}" = "--exclude .venv" ]
}

# ── get_python_path() ─────────────────────────────────────────────────────────

@test "get_python_path() with CGW_NO_VENV=1 sets PYTHON_BIN empty" {
  CGW_NO_VENV=1 get_python_path
  [ "${PYTHON_BIN}" = "" ]
}

@test "get_python_path() with CGW_NO_VENV=1 sets PYTHON_EXT empty" {
  CGW_NO_VENV=1 get_python_path
  [ "${PYTHON_EXT}" = "" ]
}

@test "get_python_path() with SKIP_VENV=1 returns 0" {
  run bash -c "
    SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    SKIP_VENV=1 get_python_path
  "
  [ "${status}" -eq 0 ]
}

@test "get_python_path() detects .venv/bin on Unix-like layout" {
  cd "${TEST_REPO_DIR}"
  mkdir -p ".venv/bin"
  get_python_path
  [ "${PYTHON_BIN}" = ".venv/bin" ]
  [ "${PYTHON_EXT}" = "" ]
  rm -rf .venv
}

@test "get_python_path() without .venv and no ruff returns error" {
  # Run in a dir that has no .venv and PATH with no ruff
  run bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PATH='/usr/bin:/bin'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    get_python_path
  "
  # Either exits 1 or prints ERROR
  [[ "${status}" -ne 0 ]] || [[ "${output}" == *"ERROR"* ]]
}

# ── log_section_start/end() ───────────────────────────────────────────────────

@test "log_section_start() outputs section header" {
  cd "${TEST_REPO_DIR}"
  init_logging "test"
  run log_section_start "MY-SECTION" "${logfile}"
  [[ "${output}" == *"MY-SECTION"* ]]
}

@test "log_section_start() outputs Started" {
  cd "${TEST_REPO_DIR}"
  init_logging "test"
  run log_section_start "MY-SECTION" "${logfile}"
  [[ "${output}" == *"Started"* ]]
}

@test "log_section_end() with exit_code=0 outputs PASSED" {
  cd "${TEST_REPO_DIR}"
  init_logging "test"
  log_section_start "MYSEC" "${logfile}"
  run log_section_end "MYSEC" "${logfile}" "0"
  [[ "${output}" == *"PASSED"* ]]
}

@test "log_section_end() with exit_code=1 outputs FAILED" {
  cd "${TEST_REPO_DIR}"
  init_logging "test"
  log_section_start "MYSEC" "${logfile}"
  run log_section_end "MYSEC" "${logfile}" "1"
  [[ "${output}" == *"FAILED"* ]]
}

# ── run_tool_with_logging() ───────────────────────────────────────────────────

@test "run_tool_with_logging() captures exit code from command" {
  cd "${TEST_REPO_DIR}"
  init_logging "test"
  run run_tool_with_logging "MOCK" "${logfile}" bash -c "exit 0"
  [ "${status}" -eq 0 ]
}

@test "run_tool_with_logging() propagates non-zero exit" {
  cd "${TEST_REPO_DIR}"
  init_logging "test"
  run run_tool_with_logging "MOCK" "${logfile}" bash -c "exit 2"
  [ "${status}" -eq 2 ]
}

@test "run_tool_with_logging() sets TOOL_ERROR_COUNT for diagnostic output" {
  cd "${TEST_REPO_DIR}"
  init_logging "test"
  run_tool_with_logging "MOCK" "${logfile}" bash -c "
    echo 'src/foo.py:10:5: E501 line too long'
    echo 'src/bar.py:22:1: F401 unused import'
    exit 1
  " || true
  [ "${TOOL_ERROR_COUNT}" -eq 2 ]
}

# ruff's default "full" format puts the location on an indented " --> file:line:col"
# line; each diagnostic must still count once (not zero, not per snippet line).
_full_format_diagnostic() {
  printf '%s\n' \
    'E741 Ambiguous variable name: `l`' \
    ' --> demo.py:2:17' \
    '  |' \
    '1 | x = [1]' \
    '2 | print(any(l for l in x))' \
    '  |                 ^' \
    '  |' \
    '' \
    'Found 1 error.'
}

@test "run_tool_with_logging() counts a ruff full-format diagnostic once" {
  cd "${TEST_REPO_DIR}"
  init_logging "test"
  run_tool_with_logging "MOCK" "${logfile}" bash -c "
    $(declare -f _full_format_diagnostic)
    _full_format_diagnostic
    exit 1
  " || true
  [ "${TOOL_ERROR_COUNT}" -eq 1 ]
}

@test "_cgw_run_pipeline_tool plain counts a ruff full-format diagnostic once" {
  cd "${TEST_REPO_DIR}"
  _cgw_run_pipeline_tool plain "MOCK" "" bash -c "
    $(declare -f _full_format_diagnostic)
    _full_format_diagnostic
    exit 1
  " > /dev/null || true
  [ "${TOOL_ERROR_COUNT}" -eq 1 ]
}

@test "run_tool_with_logging() TOOL_ERROR_COUNT=0 for clean output" {
  cd "${TEST_REPO_DIR}"
  init_logging "test"
  run_tool_with_logging "MOCK" "${logfile}" bash -c "echo 'All good'; exit 0"
  [ "${TOOL_ERROR_COUNT}" -eq 0 ]
}

# ── ensure_no_stale_index_lock() ─────────────────────────────────────────────
# Helpers — back-date a lock file to simulate a stale one.

_make_stale_lock() {
  local seconds_ago="${1:-60}"
  local f="${TEST_REPO_DIR}/.git/index.lock"
  : >"${f}"
  # GNU touch first; fall back to epoch-arithmetic for BSD/macOS
  if ! touch -d "${seconds_ago} seconds ago" "${f}" 2>/dev/null; then
    local epoch
    epoch=$(( $(date +%s) - seconds_ago ))
    touch -t "$(date -u -r "${epoch}" +%Y%m%d%H%M.%S 2>/dev/null \
              || date -u -d "@${epoch}" +%Y%m%d%H%M.%S)" "${f}"
  fi
}

_make_fresh_lock() {
  : >"${TEST_REPO_DIR}/.git/index.lock"
}

@test "ensure_no_stale_index_lock: returns 0 with no lock present" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  run ensure_no_stale_index_lock
  [ "${status}" -eq 0 ]
}

@test "ensure_no_stale_index_lock: removes stale lock with default config" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_stale_lock 60
  [ -f "${TEST_REPO_DIR}/.git/index.lock" ]
  CGW_AUTO_REMOVE_INDEX_LOCK=1 CGW_INDEX_LOCK_MAX_AGE_SECONDS=30 \
    CGW_INDEX_LOCK_WAIT_SECONDS=0 run ensure_no_stale_index_lock
  [ "${status}" -eq 0 ]
  [ ! -f "${TEST_REPO_DIR}/.git/index.lock" ]
  [[ "${output}" == *"[cgw-lock]"* ]]
  [[ "${output}" == *"Removing stale"* ]]
}

@test "ensure_no_stale_index_lock: refuses stale lock when auto-remove disabled" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_stale_lock 60
  CGW_AUTO_REMOVE_INDEX_LOCK=0 CGW_INDEX_LOCK_MAX_AGE_SECONDS=30 \
    CGW_INDEX_LOCK_WAIT_SECONDS=0 run ensure_no_stale_index_lock
  [ "${status}" -eq 1 ]
  [ -f "${TEST_REPO_DIR}/.git/index.lock" ]
  [[ "${output}" == *"CGW_AUTO_REMOVE_INDEX_LOCK=0"* ]]
}

@test "ensure_no_stale_index_lock: returns 0 when fresh lock clears during wait" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_fresh_lock
  ( sleep 1 && rm -f "${TEST_REPO_DIR}/.git/index.lock" ) &
  local bg_pid=$!
  CGW_AUTO_REMOVE_INDEX_LOCK=1 CGW_INDEX_LOCK_MAX_AGE_SECONDS=30 \
    CGW_INDEX_LOCK_WAIT_SECONDS=5 run ensure_no_stale_index_lock
  wait "${bg_pid}" 2>/dev/null || true
  [ "${status}" -eq 0 ]
  [ ! -f "${TEST_REPO_DIR}/.git/index.lock" ]
}

@test "ensure_no_stale_index_lock: returns 1 when fresh lock persists past wait" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_fresh_lock
  CGW_AUTO_REMOVE_INDEX_LOCK=1 CGW_INDEX_LOCK_MAX_AGE_SECONDS=999 \
    CGW_INDEX_LOCK_WAIT_SECONDS=2 run ensure_no_stale_index_lock
  [ "${status}" -eq 1 ]
  [ -f "${TEST_REPO_DIR}/.git/index.lock" ]
  [[ "${output}" == *"still present"* ]]
}

@test "ensure_no_stale_index_lock: removes lock after it ages past threshold during wait" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_fresh_lock
  # max_age=1s, wait=4s → after waiting the lock will be >1s old → removed
  CGW_AUTO_REMOVE_INDEX_LOCK=1 CGW_INDEX_LOCK_MAX_AGE_SECONDS=1 \
    CGW_INDEX_LOCK_WAIT_SECONDS=4 run ensure_no_stale_index_lock
  [ "${status}" -eq 0 ]
  [ ! -f "${TEST_REPO_DIR}/.git/index.lock" ]
}

@test "ensure_no_stale_index_lock: returns 2 outside a git repo" {
  local tmpdir
  tmpdir="$(mktemp -d)"
  run bash -c "
    cd '${tmpdir}'
    SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    PROJECT_ROOT='${tmpdir}'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    ensure_no_stale_index_lock
  "
  [ "${status}" -eq 2 ]
  rm -rf "${tmpdir}"
}

@test "ensure_no_stale_index_lock: treats future-dated mtime as fresh (clock skew)" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_fresh_lock
  # Bump mtime 120s into the future to simulate clock skew.
  # Use touch -d (GNU) to stay in local time; fall back to epoch arithmetic for BSD/macOS.
  # touch -t with date -u produces UTC timestamps that touch interprets as local time,
  # creating a timezone offset bug on non-UTC systems (e.g. JST = UTC+9 → 9h in the past).
  if ! touch -d "2 minutes" "${TEST_REPO_DIR}/.git/index.lock" 2>/dev/null; then
    local future_epoch
    future_epoch=$(( $(date +%s) + 120 ))
    touch -t "$(date -r "${future_epoch}" +%Y%m%d%H%M.%S)" \
      "${TEST_REPO_DIR}/.git/index.lock"
  fi
  # age=-120 clamped to 0 → treated as fresh → refuses even with wait=0
  CGW_AUTO_REMOVE_INDEX_LOCK=1 CGW_INDEX_LOCK_MAX_AGE_SECONDS=30 \
    CGW_INDEX_LOCK_WAIT_SECONDS=0 run ensure_no_stale_index_lock
  [ "${status}" -eq 1 ]
  [ -f "${TEST_REPO_DIR}/.git/index.lock" ]
}

@test "ensure_no_stale_index_lock: refuses when MERGE_HEAD present (op in progress)" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_stale_lock 60
  touch "${TEST_REPO_DIR}/.git/MERGE_HEAD"
  CGW_AUTO_REMOVE_INDEX_LOCK=1 CGW_INDEX_LOCK_MAX_AGE_SECONDS=30 \
    CGW_INDEX_LOCK_WAIT_SECONDS=0 run ensure_no_stale_index_lock
  [ "${status}" -eq 1 ]
  [ -f "${TEST_REPO_DIR}/.git/index.lock" ]
  [[ "${output}" == *"REFUSED"* ]]
  rm -f "${TEST_REPO_DIR}/.git/MERGE_HEAD"
}

@test "ensure_no_stale_index_lock: refuses when CHERRY_PICK_HEAD present" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_stale_lock 60
  touch "${TEST_REPO_DIR}/.git/CHERRY_PICK_HEAD"
  CGW_AUTO_REMOVE_INDEX_LOCK=1 CGW_INDEX_LOCK_MAX_AGE_SECONDS=30 \
    CGW_INDEX_LOCK_WAIT_SECONDS=0 run ensure_no_stale_index_lock
  [ "${status}" -eq 1 ]
  [ -f "${TEST_REPO_DIR}/.git/index.lock" ]
  rm -f "${TEST_REPO_DIR}/.git/CHERRY_PICK_HEAD"
}

@test "ensure_no_stale_index_lock: refuses when rebase-merge dir present" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_stale_lock 60
  mkdir -p "${TEST_REPO_DIR}/.git/rebase-merge"
  CGW_AUTO_REMOVE_INDEX_LOCK=1 CGW_INDEX_LOCK_MAX_AGE_SECONDS=30 \
    CGW_INDEX_LOCK_WAIT_SECONDS=0 run ensure_no_stale_index_lock
  [ "${status}" -eq 1 ]
  [ -f "${TEST_REPO_DIR}/.git/index.lock" ]
  rm -rf "${TEST_REPO_DIR}/.git/rebase-merge"
}

# A lock released by its owner between the existence check and the stat must
# count as cleared, silently. `stat` is overridden by a shell function, which
# the $(...) in the helper inherits; Bats runs each test in its own process, so
# the override cannot leak into other tests.

@test "ensure_no_stale_index_lock: returns 0 silently when the lock is released before the first stat" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_fresh_lock
  stat() {
    rm -f "${TEST_REPO_DIR}/.git/index.lock"
    return 1
  }
  CGW_INDEX_LOCK_WAIT_SECONDS=0 run ensure_no_stale_index_lock
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"Could not stat"* ]]
  [[ "${output}" != *"[cgw-lock]"* ]]
}

@test "ensure_no_stale_index_lock: returns 0 silently when the lock is released during the wait" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_fresh_lock
  local seen="${BATS_TEST_TMPDIR}/stat_seen"
  stat() {
    # First call (age check) passes through; later calls (after the wait)
    # release the lock and fail. A file, not a counter: $(...) is a subshell.
    if [[ ! -e "${seen}" ]]; then
      : >"${seen}"
      command stat "$@"
      return
    fi
    rm -f "${TEST_REPO_DIR}/.git/index.lock"
    return 1
  }
  CGW_INDEX_LOCK_MAX_AGE_SECONDS=999 CGW_INDEX_LOCK_WAIT_SECONDS=1 run ensure_no_stale_index_lock
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"still present"* ]]
}

@test "ensure_no_stale_index_lock: still returns 1 with 'Could not stat' when stat fails on a lock that remains" {
  cd "${TEST_REPO_DIR}"
  PROJECT_ROOT="${TEST_REPO_DIR}"
  _make_fresh_lock
  stat() { return 1; }
  CGW_INDEX_LOCK_WAIT_SECONDS=0 run ensure_no_stale_index_lock
  [ "${status}" -eq 1 ]
  [ -f "${TEST_REPO_DIR}/.git/index.lock" ]
  [[ "${output}" == *"Could not stat"* ]]
}

# ── cgw_create_backup_tag() ──────────────────────────────────────────────────

@test "cgw_create_backup_tag: sets CGW_BACKUP_TAG to pre-<op>-<ts>-<pid> format" {
  cd "${TEST_REPO_DIR}"
  cgw_create_backup_tag merge
  [[ "${CGW_BACKUP_TAG}" =~ ^pre-merge-[0-9]{8}_[0-9]{6}-[0-9]+$ ]]
}

@test "cgw_create_backup_tag: creates the git tag in the repo" {
  cd "${TEST_REPO_DIR}"
  cgw_create_backup_tag undo-commit
  git tag -l "${CGW_BACKUP_TAG}" | grep -q "${CGW_BACKUP_TAG}"
}

@test "cgw_create_backup_tag: unknown op returns 1 with error" {
  run bash -c "
    SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cd '${TEST_REPO_DIR}'
    cgw_create_backup_tag bogus-op 2>&1
  "
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"unknown op"* ]]
}

# ── cgw_backup_tag_glob() ────────────────────────────────────────────────────

@test "cgw_backup_tag_glob: no arg yields one pattern per op" {
  result=$(cgw_backup_tag_glob)
  line_count=$(printf '%s\n' "${result}" | wc -l | tr -d ' ')
  [ "${line_count}" -eq "${#CGW_BACKUP_OPS[@]}" ]
}

@test "cgw_backup_tag_glob: with op echoes single glob" {
  [ "$(cgw_backup_tag_glob merge)" = "pre-merge-*" ]
}

# ── cgw_list_backup_tags() ───────────────────────────────────────────────────

@test "cgw_list_backup_tags: with op returns only that op's tags" {
  cd "${TEST_REPO_DIR}"
  git tag "pre-merge-20200101_000000-1"
  git tag "pre-rebase-20200101_000000-2"
  result=$(cgw_list_backup_tags merge)
  echo "${result}" | grep -q "pre-merge-"
  run ! grep -q "pre-rebase-" <<< "${result}"
}

@test "cgw_list_backup_tags: no arg returns tags from all ops" {
  cd "${TEST_REPO_DIR}"
  git tag "pre-merge-20200102_000000-1"
  git tag "pre-bisect-20200102_000000-2"
  result=$(cgw_list_backup_tags)
  echo "${result}" | grep -q "pre-merge-"
  echo "${result}" | grep -q "pre-bisect-"
}

# ── cgw_is_local_file() ──────────────────────────────────────────────────────

@test "cgw_is_local_file: plain file exact match returns 0" {
  CGW_LOCAL_FILES="CLAUDE.md MEMORY.md"
  CGW_LOCAL_FILES_EXEMPT=""
  cgw_is_local_file "CLAUDE.md"
}

@test "cgw_is_local_file: trailing chars do NOT match (anchoring)" {
  CGW_LOCAL_FILES="MEMORY"
  CGW_LOCAL_FILES_EXEMPT=""
  run cgw_is_local_file "MEMORY.md"
  [ "${status}" -eq 1 ]
}

@test "cgw_is_local_file: substring does NOT match (anchoring)" {
  CGW_LOCAL_FILES="logs"
  CGW_LOCAL_FILES_EXEMPT=""
  run cgw_is_local_file "logs.md"
  [ "${status}" -eq 1 ]
}

@test "cgw_is_local_file: directory entry matches file inside" {
  CGW_LOCAL_FILES=".claude/"
  CGW_LOCAL_FILES_EXEMPT=""
  cgw_is_local_file ".claude/foo.md"
}

@test "cgw_is_local_file: directory entry matches the directory itself" {
  CGW_LOCAL_FILES=".claude/"
  CGW_LOCAL_FILES_EXEMPT=""
  cgw_is_local_file ".claude"
}

@test "cgw_is_local_file: directory entry does NOT match similar-prefix dir (bug #6 regression)" {
  CGW_LOCAL_FILES=".claude/"
  CGW_LOCAL_FILES_EXEMPT=""
  run cgw_is_local_file ".claudefoo"
  [ "${status}" -eq 1 ]
  run cgw_is_local_file ".claudefoo/bar"
  [ "${status}" -eq 1 ]
}

@test "cgw_is_local_file: exempt suppresses match for plain file (bug #4 regression)" {
  CGW_LOCAL_FILES="CLAUDE.md"
  CGW_LOCAL_FILES_EXEMPT="CLAUDE.md"
  run cgw_is_local_file "CLAUDE.md"
  [ "${status}" -eq 1 ]
}

@test "cgw_is_local_file: exempt suppresses match for directory entry" {
  CGW_LOCAL_FILES=".claude/"
  CGW_LOCAL_FILES_EXEMPT=".claude/keep.md"
  run cgw_is_local_file ".claude/keep.md"
  [ "${status}" -eq 1 ]
  cgw_is_local_file ".claude/other.md"
}

@test "cgw_is_local_file: empty CGW_LOCAL_FILES returns 1 for any path" {
  CGW_LOCAL_FILES=""
  CGW_LOCAL_FILES_EXEMPT=""
  run cgw_is_local_file "CLAUDE.md"
  [ "${status}" -eq 1 ]
}

# ── cgw_filter_local_files() ─────────────────────────────────────────────────

@test "cgw_filter_local_files: stdin filters and echoes matches" {
  CGW_LOCAL_FILES="CLAUDE.md .claude/"
  CGW_LOCAL_FILES_EXEMPT=""
  result=$(printf '%s\n' "CLAUDE.md" "src/foo.py" ".claude/bar" "README.md" | cgw_filter_local_files)
  echo "${result}" | grep -qx "CLAUDE.md"
  echo "${result}" | grep -qx ".claude/bar"
  run ! grep -qx "src/foo.py" <<< "${result}"
  run ! grep -qx "README.md" <<< "${result}"
}

@test "cgw_filter_local_files: returns 1 when no matches" {
  CGW_LOCAL_FILES="CLAUDE.md"
  CGW_LOCAL_FILES_EXEMPT=""
  run bash -c "
    SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_LOCAL_FILES='CLAUDE.md'
    CGW_LOCAL_FILES_EXEMPT=''
    printf '%s\n' 'src/foo.py' 'README.md' | cgw_filter_local_files
  "
  [ "${status}" -eq 1 ]
  [ -z "${output}" ]
}

@test "cgw_filter_local_files: positional args filter and echo matches" {
  CGW_LOCAL_FILES="CLAUDE.md .claude/"
  CGW_LOCAL_FILES_EXEMPT=""
  result=$(cgw_filter_local_files "CLAUDE.md" "src/foo.py" ".claude/bar")
  echo "${result}" | grep -qx "CLAUDE.md"
  echo "${result}" | grep -qx ".claude/bar"
  run ! grep -qx "src/foo.py" <<< "${result}"
}

# ── cgw_classify_conflicts() ─────────────────────────────────────────────────

@test "cgw_classify_conflicts: empty input sets TOTAL=0 and returns 1" {
  run cgw_classify_conflicts ""
  [ "${status}" -eq 1 ]
  [ "${CGW_CONFLICT_TOTAL}" -eq 0 ]
}

@test "cgw_classify_conflicts: single DU line populates DU_FILES and TOTAL=1" {
  cgw_classify_conflicts "DU src/foo.py"
  [ "${CGW_CONFLICT_TOTAL}" -eq 1 ]
  [ "${#CGW_CONFLICT_DU_FILES[@]}" -eq 1 ]
  [ "${CGW_CONFLICT_DU_FILES[0]}" = "src/foo.py" ]
  [ "${#CGW_CONFLICT_UU_FILES[@]}" -eq 0 ]
}

@test "cgw_classify_conflicts: single DD line populates DD_FILES" {
  cgw_classify_conflicts "DD old/file.txt"
  [ "${CGW_CONFLICT_TOTAL}" -eq 1 ]
  [ "${#CGW_CONFLICT_DD_FILES[@]}" -eq 1 ]
  [ "${CGW_CONFLICT_DD_FILES[0]}" = "old/file.txt" ]
}

@test "cgw_classify_conflicts: UU, AU, AA, UD, AD, DA each populate their array" {
  cgw_classify_conflicts "UU a.py
AU b.py
AA c.py
UD d.py
AD e.py
DA f.py"
  [ "${CGW_CONFLICT_TOTAL}" -eq 6 ]
  [ "${#CGW_CONFLICT_UU_FILES[@]}" -eq 1 ]
  [ "${#CGW_CONFLICT_AU_FILES[@]}" -eq 1 ]
  [ "${#CGW_CONFLICT_AA_FILES[@]}" -eq 1 ]
  [ "${#CGW_CONFLICT_UD_FILES[@]}" -eq 1 ]
  [ "${#CGW_CONFLICT_AD_FILES[@]}" -eq 1 ]
  [ "${#CGW_CONFLICT_DA_FILES[@]}" -eq 1 ]
}

# ── cgw_conflict_path_is_binary() / cgw_resolve_safe_conflicts() ─────────────

# Mid-merge repo with a DU conflict on <file>; $2 = printf format of their content.
_make_du_repo() {
  local file="$1" content="$2"
  git init --quiet -b main "${BATS_TEST_TMPDIR}/du"
  cd "${BATS_TEST_TMPDIR}/du" || return 1
  git config user.email t@t && git config user.name t
  printf 'base\n' > "${file}"
  git add . && git commit --quiet -m base
  git checkout --quiet -b theirs
  printf "${content}" > "${file}"
  git commit --quiet -am theirs
  git checkout --quiet main
  git rm --quiet -- "${file}" && git commit --quiet -m ours
  git merge theirs >/dev/null 2>&1 || true
}

@test "cgw_conflict_path_is_binary: text blob is not binary" {
  _make_du_repo f.txt 'hello\nworld\n'
  run cgw_conflict_path_is_binary f.txt
  [ "${status}" -eq 1 ]
}

@test "cgw_conflict_path_is_binary: NUL byte in their blob is binary" {
  _make_du_repo f.dat 'ab\0cd\n'
  run cgw_conflict_path_is_binary f.dat
  [ "${status}" -eq 0 ]
}

@test "cgw_conflict_path_is_binary: gitattributes binary marks a path binary" {
  git init --quiet -b main "${BATS_TEST_TMPDIR}/du"
  cd "${BATS_TEST_TMPDIR}/du" || return 1
  printf '*.dat binary\n' > .gitattributes
  run cgw_conflict_path_is_binary plain.dat
  [ "${status}" -eq 0 ]
}

@test "cgw_resolve_safe_conflicts: DU halts without the opt-in and leaves the index conflicted" {
  _make_du_repo f.txt 'hello\n'
  unset CGW_AUTO_RESOLVE_MODIFY_DELETE
  run cgw_resolve_safe_conflicts merge main
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Modify/delete conflicts require manual resolution"* ]]
  [ -n "$(git diff --name-only --diff-filter=U)" ]
}

@test "cgw_resolve_safe_conflicts: DD is auto-resolved even without the opt-in" {
  git init --quiet -b main "${BATS_TEST_TMPDIR}/dd"
  cd "${BATS_TEST_TMPDIR}/dd" || return 1
  git config user.email t@t && git config user.name t
  printf 'x\n' > f.txt
  git add . && git commit --quiet -m base
  # Fabricate a DD index entry: only the stage-1 (base) entry remains.
  local blob
  blob=$(git rev-parse HEAD:f.txt)
  git rm --quiet --cached f.txt
  printf '100644 %s 1\tf.txt\n' "${blob}" | git update-index --index-info
  unset CGW_AUTO_RESOLVE_MODIFY_DELETE
  run cgw_resolve_safe_conflicts merge main
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"both-deleted"* ]]
}

@test "cgw_resolve_safe_conflicts: DD path that looks like a flag is removed as a path" {
  git init --quiet -b main "${BATS_TEST_TMPDIR}/dd-flag"
  cd "${BATS_TEST_TMPDIR}/dd-flag" || return 1
  git config user.email t@t && git config user.name t
  printf 'x\n' > ./-f
  git add -- ./-f && git commit --quiet -m base
  local blob
  blob=$(git rev-parse HEAD:-f)
  git rm --quiet --cached -- -f
  printf '100644 %s 1\t-f\n' "${blob}" | git update-index --index-info
  unset CGW_AUTO_RESOLVE_MODIFY_DELETE
  run cgw_resolve_safe_conflicts merge main
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Removed (both deleted): -f"* ]]
  [ -z "$(git ls-files -- -f)" ]
}

@test "cgw_resolve_safe_conflicts: opt-in DU path that looks like a flag is removed as a path" {
  _make_du_repo -f.txt 'hello\n'
  export CGW_AUTO_RESOLVE_MODIFY_DELETE=1
  run cgw_resolve_safe_conflicts merge main
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Removed: -f.txt"* ]]
  [ -z "$(git diff --name-only --diff-filter=U)" ]
}

@test "cgw_classify_conflicts: mixed DU+UU assigns to correct arrays" {
  cgw_classify_conflicts "DU a.py
UU b.py
DU c.py"
  [ "${CGW_CONFLICT_TOTAL}" -eq 3 ]
  [ "${#CGW_CONFLICT_DU_FILES[@]}" -eq 2 ]
  [ "${#CGW_CONFLICT_UU_FILES[@]}" -eq 1 ]
  [ "${CGW_CONFLICT_DU_FILES[0]}" = "a.py" ]
  [ "${CGW_CONFLICT_DU_FILES[1]}" = "c.py" ]
  [ "${CGW_CONFLICT_UU_FILES[0]}" = "b.py" ]
}

@test "cgw_classify_conflicts: non-conflict prefixes are ignored" {
  # Returns 1 (no conflicts); || true prevents bats treating return-1 as test failure.
  cgw_classify_conflicts "?? new.py
 M staged.py
M  worktree.py" || true
  [ "${CGW_CONFLICT_TOTAL}" -eq 0 ]
  [ "${#CGW_CONFLICT_DU_FILES[@]}" -eq 0 ]
}

@test "cgw_classify_conflicts: returns 0 (has conflicts) when TOTAL > 0" {
  run cgw_classify_conflicts "UU conflict.py"
  [ "${status}" -eq 0 ]
}

@test "cgw_classify_conflicts: blank lines in input are ignored" {
  cgw_classify_conflicts "DU a.py

UU b.py
"
  [ "${CGW_CONFLICT_TOTAL}" -eq 2 ]
}

@test "cgw_classify_conflicts: second call resets arrays from prior call" {
  cgw_classify_conflicts "DU a.py"
  [ "${CGW_CONFLICT_TOTAL}" -eq 1 ]
  cgw_classify_conflicts "UU b.py"
  [ "${CGW_CONFLICT_TOTAL}" -eq 1 ]
  [ "${#CGW_CONFLICT_DU_FILES[@]}" -eq 0 ]
  [ "${#CGW_CONFLICT_UU_FILES[@]}" -eq 1 ]
}

# ── cgw_validate_commit_message() ─────────────────────────────────────────────

@test "cgw_validate_commit_message accepts all built-in prefixes" {
  for prefix in feat fix docs chore test refactor style perf build ci revert; do
    run cgw_validate_commit_message "${prefix}: description"
    [ "${status}" -eq 0 ]
  done
}

@test "cgw_validate_commit_message accepts build, ci and revert with a scope" {
  for prefix in build ci revert; do
    run cgw_validate_commit_message "${prefix}(lint): description"
    [ "${status}" -eq 0 ]
    run cgw_validate_commit_message "${prefix}(lint)!: description"
    [ "${status}" -eq 0 ]
  done
}

@test "cgw_validate_commit_message accepts a CGW_EXTRA_PREFIXES custom type" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export CGW_EXTRA_PREFIXES='cuda'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_validate_commit_message 'cuda: add kernel'
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_validate_commit_message rejects empty message" {
  run cgw_validate_commit_message ""
  [ "${status}" -eq 1 ]
}

@test "cgw_validate_commit_message rejects unprefixed message" {
  run cgw_validate_commit_message "add something without a type"
  [ "${status}" -eq 1 ]
}

@test "cgw_validate_commit_message rejects unknown prefix" {
  run cgw_validate_commit_message "wip: work in progress"
  [ "${status}" -eq 1 ]
}

# Regression: grep over the whole message accepted a body line with the prefix.
@test "cgw_validate_commit_message reads the subject line only" {
  run cgw_validate_commit_message $'feat: subject\n\nbody text\n\nCo-Authored-By: A <a@example.com>'
  [ "${status}" -eq 0 ]
  run cgw_validate_commit_message $'Add a thing\n\nfix: a body line with a prefix'
  [ "${status}" -eq 1 ]
}

# Regression: the subject split ran before leading blank lines were dropped, so
# $'\nfix: a' got an empty subject. Git strips leading blank lines on commit.
@test "cgw_validate_commit_message skips leading blank and whitespace-only lines" {
  run cgw_validate_commit_message $'\nfix: a'
  [ "${status}" -eq 0 ]
  run cgw_validate_commit_message $'\n \r\n\t\nfix: a'
  [ "${status}" -eq 0 ]
}

@test "cgw_validate_commit_message keeps leading spaces on the subject line" {
  run cgw_validate_commit_message $'\n  fix: a'
  [ "${status}" -eq 1 ]
}

# The subjects `git commit --fixup` / `--squash` / `--fixup=amend:` write, which
# rebase_safe.sh --autosquash needs. They were rejected as non-conventional.
@test "cgw_validate_commit_message accepts fixup!, squash! and amend! before a valid subject" {
  local msg
  for msg in "fixup! fix: a" "squash! feat(api): b" "amend! docs!: c" \
    "fixup! fixup! fix: a" "squash! fixup! amend! chore: d" $'fixup! fix: a\n\nbody'; do
    run cgw_validate_commit_message "${msg}"
    [ "${status}" -eq 0 ] || { echo "rejected: ${msg}"; false; }
  done
}

@test "cgw_validate_commit_message rejects an autosquash marker before an invalid subject" {
  local msg
  for msg in "fixup! wip: a" "fixup! add a thing" "fixup! " "fixup!" "fixup!fix: a" \
    "Fixup! fix: a" "fixup!  fix: a" "drop! fix: a" " fixup! fix: a"; do
    run cgw_validate_commit_message "${msg}"
    [ "${status}" -eq 1 ] || { echo "accepted: ${msg}"; false; }
  done
}

@test "cgw_validate_commit_message: a fixup! subject keeps the CGW_EXTRA_PREFIXES types" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export CGW_EXTRA_PREFIXES='cuda'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_validate_commit_message 'fixup! cuda: add kernel'
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_is_autosquash_subject matches only a leading marker on the subject line" {
  local msg
  for msg in "fixup! fix: a" "squash! x" "amend! fix: a" $'\nfixup! fix: a'; do
    run cgw_is_autosquash_subject "${msg}"
    [ "${status}" -eq 0 ] || { echo "not matched: ${msg}"; false; }
  done
  for msg in "fix: a" "fix: fixup! a" $'fix: a\n\nfixup! b' "fixup!fix: a"; do
    run cgw_is_autosquash_subject "${msg}"
    [ "${status}" -eq 1 ] || { echo "matched: ${msg}"; false; }
  done
}

@test "cgw_commit_subject_length measures a fixup! subject without the markers" {
  run cgw_commit_subject_length "fixup! fixup! fix: abcde" prefixed
  [ "${output}" = "5" ]
}

# Regression: the bare "type:" pattern rejected valid conventional-commits
# scoped prefixes (fix(pyccsl):) with a generic warning; agents then grepped
# the wrapper source for the regex and stripped the scope to get through.

@test "cgw_validate_commit_message accepts scoped prefix" {
  run cgw_validate_commit_message "fix(pyccsl): repair budget formula"
  [ "${status}" -eq 0 ]
}

@test "cgw_validate_commit_message accepts scopes with dots, slashes, dashes" {
  for msg in "feat(SKILL.md): x" "fix(scripts/git): y" "docs(my-scope): z"; do
    run cgw_validate_commit_message "${msg}"
    [ "${status}" -eq 0 ]
  done
}

@test "cgw_validate_commit_message accepts breaking-change marker" {
  run cgw_validate_commit_message "feat!: drop legacy flags"
  [ "${status}" -eq 0 ]
  run cgw_validate_commit_message "feat(api)!: drop legacy flags"
  [ "${status}" -eq 0 ]
}

@test "cgw_validate_commit_message rejects empty and unclosed scopes" {
  run cgw_validate_commit_message "fix(): empty scope"
  [ "${status}" -eq 1 ]
  run cgw_validate_commit_message "fix(pyccsl: unclosed scope"
  [ "${status}" -eq 1 ]
}

@test "cgw_validate_commit_message rejects scope on unknown prefix" {
  run cgw_validate_commit_message "wip(pyccsl): still not a valid type"
  [ "${status}" -eq 1 ]
}

# ── cgw_branch_is_freeform() ──────────────────────────────────────────────────

@test "cgw_branch_is_freeform: empty CGW_FREEFORM_MESSAGE_BRANCHES returns 1" {
  CGW_FREEFORM_MESSAGE_BRANCHES=""
  run cgw_branch_is_freeform "up/x"
  [ "${status}" -eq 1 ]
}

@test "cgw_branch_is_freeform: exact branch name matches" {
  CGW_FREEFORM_MESSAGE_BRANCHES="up-exact"
  cgw_branch_is_freeform "up-exact"
}

@test "cgw_branch_is_freeform: glob matches nested branch names" {
  CGW_FREEFORM_MESSAGE_BRANCHES="up/*"
  cgw_branch_is_freeform "up/x"
  cgw_branch_is_freeform "up/a/b"
}

@test "cgw_branch_is_freeform: glob does NOT match unrelated or non-prefixed branches" {
  CGW_FREEFORM_MESSAGE_BRANCHES="up/*"
  run cgw_branch_is_freeform "upstream"
  [ "${status}" -eq 1 ]
  run cgw_branch_is_freeform "feature/up/x"
  [ "${status}" -eq 1 ]
}

@test "cgw_branch_is_freeform: multiple space-separated patterns" {
  CGW_FREEFORM_MESSAGE_BRANCHES="up/* release/*"
  cgw_branch_is_freeform "up/x"
  cgw_branch_is_freeform "release/1.0"
  run cgw_branch_is_freeform "development"
  [ "${status}" -eq 1 ]
}

@test "cgw_branch_is_freeform: empty branch name never matches, even a bare '*' glob" {
  CGW_FREEFORM_MESSAGE_BRANCHES="*"
  run cgw_branch_is_freeform ""
  [ "${status}" -eq 1 ]
}

# ── cgw_branch_matches_freeform_glob() / cgw_branch_is_guarded() ──────────────
# CGW_SOURCE_BRANCH/CGW_TARGET_BRANCH/CGW_PROTECTED_BRANCHES are set by
# _config.sh from the test repo (main/development), so a wildcard glob must
# still never exempt them from cgw_branch_is_freeform.

@test "cgw_branch_matches_freeform_glob: empty branch name never matches, even a bare '*' glob" {
  CGW_FREEFORM_MESSAGE_BRANCHES="*"
  run cgw_branch_matches_freeform_glob ""
  [ "${status}" -eq 1 ]
}

@test "cgw_branch_is_guarded: target branch is guarded" {
  cgw_branch_is_guarded "${CGW_TARGET_BRANCH}"
}

@test "cgw_branch_is_guarded: source branch is guarded" {
  # CGW_SOURCE_BRANCH has no auto-detect (unlike CGW_TARGET_BRANCH) -- it is
  # only ever populated from .cgw.conf, which is git-ignored and absent in a
  # fresh checkout. Set it explicitly so this test doesn't depend on the
  # ambient environment.
  CGW_SOURCE_BRANCH="development"
  cgw_branch_is_guarded "${CGW_SOURCE_BRANCH}"
}

@test "cgw_branch_is_guarded: unrelated branch is not guarded" {
  run cgw_branch_is_guarded "up/x"
  [ "${status}" -eq 1 ]
}

@test "cgw_branch_is_freeform: a wildcard glob matches the glob but is still refused for a guarded branch" {
  CGW_FREEFORM_MESSAGE_BRANCHES="*"
  cgw_branch_matches_freeform_glob "${CGW_TARGET_BRANCH}"
  run cgw_branch_is_freeform "${CGW_TARGET_BRANCH}"
  [ "${status}" -eq 1 ]
}

@test "cgw_branch_is_freeform: source branch is never exempted even with a matching glob" {
  # CGW_SOURCE_BRANCH has no auto-detect -- see note above.
  CGW_SOURCE_BRANCH="development"
  CGW_FREEFORM_MESSAGE_BRANCHES="${CGW_SOURCE_BRANCH}"
  cgw_branch_matches_freeform_glob "${CGW_SOURCE_BRANCH}"
  run cgw_branch_is_freeform "${CGW_SOURCE_BRANCH}"
  [ "${status}" -eq 1 ]
}

@test "cgw_branch_is_freeform: a CGW_PROTECTED_BRANCHES entry is never exempted even with a matching glob" {
  CGW_PROTECTED_BRANCHES="staging"
  CGW_FREEFORM_MESSAGE_BRANCHES="staging"
  cgw_branch_matches_freeform_glob "staging"
  run cgw_branch_is_freeform "staging"
  [ "${status}" -eq 1 ]
}

@test "cgw_branch_is_freeform: an ordinary branch matching the glob is still exempt (guard doesn't overreach)" {
  CGW_FREEFORM_MESSAGE_BRANCHES="up/*"
  cgw_branch_is_freeform "up/x"
}

# ── cgw_branch_is_protected() ─────────────────────────────────────────────────

@test "cgw_branch_is_protected: empty branch returns 1" {
  run cgw_branch_is_protected ""
  [ "${status}" -eq 1 ]
}

@test "cgw_branch_is_protected: policy guarded (default) matches source, target, and protected branches" {
  CGW_SOURCE_BRANCH="development"
  CGW_TARGET_BRANCH="main"
  CGW_PROTECTED_BRANCHES="staging prod"

  cgw_branch_is_protected "development"
  cgw_branch_is_protected "main"
  cgw_branch_is_protected "staging"
  cgw_branch_is_protected "prod"
  cgw_branch_is_protected "refs/heads/main"

  run cgw_branch_is_protected "feature/new"
  [ "${status}" -eq 1 ]
}

@test "cgw_branch_is_protected: policy cleanup protects source, target, main, master, and protected" {
  CGW_SOURCE_BRANCH="development"
  CGW_TARGET_BRANCH="release/1.0"
  CGW_PROTECTED_BRANCHES="staging"

  cgw_branch_is_protected "development" --policy cleanup
  cgw_branch_is_protected "release/1.0" --policy cleanup
  cgw_branch_is_protected "main" --policy cleanup
  cgw_branch_is_protected "master" --policy cleanup
  cgw_branch_is_protected "staging" --policy cleanup

  run cgw_branch_is_protected "feature/cleanup-me" --policy cleanup
  [ "${status}" -eq 1 ]
}

@test "cgw_branch_is_protected: policy push only protects configured protected branches" {
  CGW_SOURCE_BRANCH="development"
  CGW_TARGET_BRANCH="main"
  CGW_PROTECTED_BRANCHES="main staging"

  cgw_branch_is_protected "main" --policy push
  cgw_branch_is_protected "staging" --policy push

  run cgw_branch_is_protected "development" --policy push
  [ "${status}" -eq 1 ]
  run cgw_branch_is_protected "feature/x" --policy push
  [ "${status}" -eq 1 ]
}

# ── cgw_is_tree_clean() & cgw_require_clean_tree() ────────────────────────────

@test "cgw_is_tree_clean: returns 0 on clean repository" {
  cd "${TEST_REPO_DIR}"
  cgw_is_tree_clean
}

@test "cgw_is_tree_clean: returns 1 on unstaged tracked modification" {
  cd "${TEST_REPO_DIR}"
  echo "dirty" >> README.md
  run cgw_is_tree_clean
  git checkout HEAD -- README.md
  [ "${status}" -eq 1 ]
}

@test "cgw_is_tree_clean: returns 1 on staged modification" {
  cd "${TEST_REPO_DIR}"
  echo "staged dirty" >> README.md
  git add README.md
  run cgw_is_tree_clean
  git reset HEAD README.md
  git checkout HEAD -- README.md
  [ "${status}" -eq 1 ]
}

@test "cgw_is_tree_clean: returns 0 when only untracked files are present" {
  cd "${TEST_REPO_DIR}"
  echo "scratch" > untracked_scratch_file.txt
  run cgw_is_tree_clean
  rm -f untracked_scratch_file.txt
  [ "${status}" -eq 0 ]
}

@test "cgw_is_tree_clean: returns 1 when skip-worktree file is modified on disk" {
  cd "${TEST_REPO_DIR}"
  git update-index --skip-worktree README.md
  echo "skip-worktree edit" >> README.md
  run cgw_is_tree_clean
  git update-index --no-skip-worktree README.md
  git checkout HEAD -- README.md
  [ "${status}" -eq 1 ]
}

@test "cgw_is_tree_clean: returns 1 when skip-worktree file is deleted on disk" {
  cd "${TEST_REPO_DIR}"
  git update-index --skip-worktree README.md
  rm -f README.md
  run cgw_is_tree_clean
  git update-index --no-skip-worktree README.md
  git checkout HEAD -- README.md
  [ "${status}" -eq 1 ]
}

@test "cgw_tree_dirty_paths: emits deleted skip-worktree file" {
  cd "${TEST_REPO_DIR}"
  git update-index --skip-worktree README.md
  rm -f README.md
  run cgw_tree_dirty_paths
  git update-index --no-skip-worktree README.md
  git checkout HEAD -- README.md
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"README.md"* ]]
}

@test "cgw_require_clean_tree: returns 0 when tree is clean" {
  cd "${TEST_REPO_DIR}"
  cgw_require_clean_tree --on-dirty fail
  [ "${_CGW_TREE_WAS_STASHED}" -eq 0 ]
}

@test "cgw_require_clean_tree: --on-dirty fail exits 1 with recovery notice" {
  cd "${TEST_REPO_DIR}"
  echo "dirty" >> README.md
  run cgw_require_clean_tree --on-dirty fail --reason "merge test"
  git checkout HEAD -- README.md
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"[FAIL] Working tree has uncommitted changes -- merge test"* ]]
  [[ "${output}" == *"stash_work.sh push"* ]]
}

@test "cgw_require_clean_tree: --on-dirty stash auto-stashes changes" {
  cd "${TEST_REPO_DIR}"
  echo "dirty" >> README.md
  run cgw_require_clean_tree --on-dirty stash --stash-msg "test stash"
  [ "${status}" -eq 0 ]
  cgw_is_tree_clean
}

@test "cgw_require_clean_tree: --on-dirty confirm-abort aborts in non-interactive mode" {
  cd "${TEST_REPO_DIR}"
  echo "dirty" >> README.md
  CGW_NON_INTERACTIVE=1 run cgw_require_clean_tree --on-dirty confirm-abort --reason "rollback test"
  git checkout HEAD -- README.md
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"These changes will be LOST during rollback test!"* ]]
}

@test "cgw_require_clean_tree: --on-dirty confirm-stash stashes changes and sets sentinel" {
  cd "${TEST_REPO_DIR}"
  echo "dirty" >> README.md
  _CGW_TREE_WAS_STASHED=0
  CGW_NON_INTERACTIVE=1 cgw_require_clean_tree --on-dirty confirm-stash --reason "sync test"
  [ "${_CGW_TREE_WAS_STASHED}" -eq 1 ]
  cgw_is_tree_clean
  git stash pop
  git checkout HEAD -- README.md
}

@test "cgw_require_clean_tree: --on-dirty confirm-stash aborts when the user answers no" {
  cd "${TEST_REPO_DIR}"
  echo "dirty" >> README.md
  # A typed "n" at a forced prompt (CGW_NON_INTERACTIVE=0): with no TTY and no flag the
  # prompt would take its accept policy and stash instead (ADR-0008).
  run bash -c "
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cd '${TEST_REPO_DIR}'
    echo 'n' | CGW_NON_INTERACTIVE=0 cgw_require_clean_tree --on-dirty confirm-stash --reason 'sync test'
  "
  git checkout HEAD -- README.md
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Aborted -- commit or stash manually"* ]]
}

@test "cgw_require_clean_tree: --on-dirty confirm-stash returns 1 and leaves sentinel unset if stash fails" {
  cd "${TEST_REPO_DIR}"
  echo "dirty" >> README.md
  run bash -c "
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cd '${TEST_REPO_DIR}'
    git() {
      if [[ \"\$*\" == *\"stash push\"* ]]; then
        echo 'fatal: mock stash push failure' >&2
        return 1
      fi
      command git \"\$@\"
    }
    _CGW_TREE_WAS_STASHED=0
    CGW_NON_INTERACTIVE=1 cgw_require_clean_tree --on-dirty confirm-stash --reason 'sync test'
    rc=\$?
    echo \"rc=\${rc}\"
    echo \"sentinel=\${_CGW_TREE_WAS_STASHED}\"
    exit \${rc}
  "
  git checkout HEAD -- README.md
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"rc=1"* ]]
  [[ "${output}" == *"sentinel=0"* ]]
  [[ "${output}" == *"Failed to stash changes"* ]]
}

# ── cgw_freeform_message_check() ──────────────────────────────────────────────

@test "cgw_freeform_message_check: unset CGW_FREEFORM_MESSAGE_CHECK returns 0" {
  CGW_FREEFORM_MESSAGE_CHECK=""
  cgw_freeform_message_check "any message"
}

@test "cgw_freeform_message_check: passing command returns 0" {
  local check_script
  check_script="$(mktemp)"
  printf '#!/usr/bin/env bash\nexit 0\n' >"${check_script}"
  chmod +x "${check_script}"
  CGW_FREEFORM_MESSAGE_CHECK="${check_script}"
  cgw_freeform_message_check "Present track_anything count as a one-channel CHOP"
}

@test "cgw_freeform_message_check: failing command returns 1" {
  local check_script
  check_script="$(mktemp)"
  printf '#!/usr/bin/env bash\nexit 1\n' >"${check_script}"
  chmod +x "${check_script}"
  CGW_FREEFORM_MESSAGE_CHECK="${check_script}"
  run cgw_freeform_message_check "bad message"
  [ "${status}" -eq 1 ]
}

@test "cgw_freeform_message_check: message reaches the command via a file argument" {
  local check_script
  check_script="$(mktemp)"
  printf '#!/usr/bin/env bash\ncat "$1"\n' >"${check_script}"
  chmod +x "${check_script}"
  CGW_FREEFORM_MESSAGE_CHECK="${check_script}"
  run cgw_freeform_message_check "Co-Authored-By: Claude <noreply@anthropic.com>"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Co-Authored-By: Claude"* ]]
}

@test "cgw_freeform_message_check: missing command fails closed" {
  # Same [[ ! -x "${cmd}" ]] guard also covers "exists but not executable" --
  # not separately testable here since this platform's temp/project mounts
  # mark every regular file executable regardless of chmod (verified: chmod -x
  # is a no-op in this environment), so there is no way to construct a
  # present-but-non-executable file to exercise that branch distinctly.
  CGW_FREEFORM_MESSAGE_CHECK="does-not-exist.sh"
  run cgw_freeform_message_check "any message"
  [ "${status}" -eq 1 ]
}

# ── cgw_commit_message_mode() / cgw_check_commit_message() ────────────────────
# The mode functions set globals, so these tests call them directly (not via
# `run`, which would hide the globals in a subshell).

@test "cgw_commit_message_mode: ordinary branch is conventional, glob not ignored" {
  CGW_FREEFORM_MESSAGE_BRANCHES=""
  cgw_commit_message_mode "feature/x"
  [ "${CGW_MSG_MODE}" = "conventional" ]
  [ "${CGW_MSG_GLOB_IGNORED}" -eq 0 ]
}

@test "cgw_commit_message_mode: branch matching the glob is freeform" {
  CGW_FREEFORM_MESSAGE_BRANCHES="up/*"
  cgw_commit_message_mode "up/x"
  [ "${CGW_MSG_MODE}" = "freeform" ]
  [ "${CGW_MSG_GLOB_IGNORED}" -eq 0 ]
}

@test "cgw_commit_message_mode: guarded branch matching the glob stays conventional and flags the ignored glob" {
  CGW_FREEFORM_MESSAGE_BRANCHES="*"
  cgw_commit_message_mode "${CGW_TARGET_BRANCH}"
  [ "${CGW_MSG_MODE}" = "conventional" ]
  [ "${CGW_MSG_GLOB_IGNORED}" -eq 1 ]
}

@test "cgw_commit_message_mode: a second call resets the ignored-glob flag" {
  CGW_FREEFORM_MESSAGE_BRANCHES="*"
  cgw_commit_message_mode "${CGW_TARGET_BRANCH}"
  [ "${CGW_MSG_GLOB_IGNORED}" -eq 1 ]
  cgw_commit_message_mode "up/x"
  [ "${CGW_MSG_MODE}" = "freeform" ]
  [ "${CGW_MSG_GLOB_IGNORED}" -eq 0 ]
}

@test "cgw_check_commit_message: conventional mode accepts a prefixed message" {
  CGW_FREEFORM_MESSAGE_BRANCHES=""
  cgw_commit_message_mode "feature/x"
  cgw_check_commit_message "fix: correct typo"
}

@test "cgw_check_commit_message: conventional mode returns 2 for a message without a type prefix" {
  CGW_FREEFORM_MESSAGE_BRANCHES=""
  cgw_commit_message_mode "feature/x"
  run cgw_check_commit_message "Correct typo"
  [ "${status}" -eq 2 ]
}

@test "cgw_check_commit_message: freeform mode accepts any message when no delegated check is set" {
  CGW_FREEFORM_MESSAGE_BRANCHES="up/*"
  CGW_FREEFORM_MESSAGE_CHECK=""
  cgw_commit_message_mode "up/x"
  cgw_check_commit_message "Present track_anything count as a one-channel CHOP"
}

@test "cgw_check_commit_message: freeform mode returns 1 when the delegated check rejects" {
  local check_script
  check_script="$(mktemp)"
  printf '#!/usr/bin/env bash\nexit 1\n' >"${check_script}"
  chmod +x "${check_script}"
  CGW_FREEFORM_MESSAGE_BRANCHES="up/*"
  CGW_FREEFORM_MESSAGE_CHECK="${check_script}"
  cgw_commit_message_mode "up/x"
  run cgw_check_commit_message "bad message"
  [ "${status}" -eq 1 ]
}

@test "cgw_check_commit_message: freeform mode does not apply the conventional-format rule" {
  CGW_FREEFORM_MESSAGE_BRANCHES="up/*"
  CGW_FREEFORM_MESSAGE_CHECK=""
  cgw_commit_message_mode "up/x"
  # Same message the conventional-mode test above rejects with 2.
  cgw_check_commit_message "Correct typo"
}

# ── cgw_commit_subject_length() ───────────────────────────────────────────────

@test "cgw_commit_subject_length: prefixed drops the type and one space" {
  run cgw_commit_subject_length "fix: abcde" prefixed
  [ "${status}" -eq 0 ]
  [ "${output}" = "5" ]
}

@test "cgw_commit_subject_length: prefixed handles a type with no space after the colon" {
  run cgw_commit_subject_length "fix:abcde" prefixed
  [ "${output}" = "5" ]
}

@test "cgw_commit_subject_length: prefixed measures the first line only" {
  run cgw_commit_subject_length $'fix: abcde\n\nA long body line that must not count.' prefixed
  [ "${output}" = "5" ]
}

@test "cgw_commit_subject_length: whole keeps the prefix and any colon in the prose" {
  run cgw_commit_subject_length "Merge a: b into c" whole
  [ "${output}" = "17" ]
}

@test "cgw_commit_subject_length: whole measures the first line only" {
  run cgw_commit_subject_length $'abcde\nsecond line' whole
  [ "${output}" = "5" ]
}

@test "cgw_commit_subject: a whitespace-only message gives an empty subject" {
  run cgw_commit_subject $'\n   '
  [ "${output}" = "" ]
  run cgw_commit_subject "   "
  [ "${output}" = "" ]
}

@test "cgw_commit_subject: trims trailing whitespace and a CR, keeps leading spaces" {
  run cgw_commit_subject $'\r\nfix: abcde \r\n\r\nbody'
  [ "${output}" = "fix: abcde" ]
  run cgw_commit_subject $'  fix: a'
  [ "${output}" = "  fix: a" ]
}

@test "cgw_commit_subject_length: skips leading blank lines" {
  run cgw_commit_subject_length $'\n\nfix: abcde\n\nbody' prefixed
  [ "${output}" = "5" ]
  run cgw_commit_subject_length $'\n \nabcde' whole
  [ "${output}" = "5" ]
}

# ── cgw_resolve_lint_binary() ─────────────────────────────────────────────────

@test "cgw_resolve_lint_binary: returns venv path when binary exists in PYTHON_BIN" {
  local fake_venv
  fake_venv="$(mktemp -d)"
  touch "${fake_venv}/ruff"
  PYTHON_BIN="${fake_venv}" PYTHON_EXT="" run cgw_resolve_lint_binary ruff
  [ "${status}" -eq 0 ]
  [ "${output}" = "${fake_venv}/ruff" ]
  rm -rf "${fake_venv}"
}

@test "cgw_resolve_lint_binary: falls back to system cmd when binary absent from PYTHON_BIN" {
  local fake_venv
  fake_venv="$(mktemp -d)"
  PYTHON_BIN="${fake_venv}" PYTHON_EXT="" run cgw_resolve_lint_binary ruff
  [ "${status}" -eq 0 ]
  [ "${output}" = "ruff" ]
  rm -rf "${fake_venv}"
}

@test "cgw_resolve_lint_binary: respects PYTHON_EXT suffix" {
  local fake_venv
  fake_venv="$(mktemp -d)"
  touch "${fake_venv}/ruff.exe"
  PYTHON_BIN="${fake_venv}" PYTHON_EXT=".exe" run cgw_resolve_lint_binary ruff
  [ "${status}" -eq 0 ]
  [ "${output}" = "${fake_venv}/ruff.exe" ]
  rm -rf "${fake_venv}"
}

# ── cgw_strip_path_arg() ──────────────────────────────────────────────────────

@test "cgw_strip_path_arg: strips trailing token from multi-token string" {
  run cgw_strip_path_arg "check --select E ."
  [ "${status}" -eq 0 ]
  [ "${output}" = "check --select E" ]
}

@test "cgw_strip_path_arg: returns single token unchanged" {
  run cgw_strip_path_arg "check"
  [ "${status}" -eq 0 ]
  [ "${output}" = "check" ]
}

@test "cgw_strip_path_arg: strips trailing path placeholder dot" {
  run cgw_strip_path_arg "format --check ."
  [ "${status}" -eq 0 ]
  [ "${output}" = "format --check" ]
}

@test "cgw_strip_path_arg: removes an explicit {files} token (any position)" {
  run cgw_strip_path_arg "check {files} --fix"
  [ "${status}" -eq 0 ]
  [ "${output}" = "check --fix" ]
}

@test "cgw_strip_path_arg: removes a non-trailing '.' path (A3 regression)" {
  # Old impl stripped only the LAST token, leaving '.' → whole-repo scan.
  run cgw_strip_path_arg "check . --fix"
  [ "${status}" -eq 0 ]
  [ "${output}" = "check --fix" ]
}

@test "cgw_strip_path_arg: {files} takes precedence over a literal '.'" {
  run cgw_strip_path_arg "check . {files}"
  [ "${status}" -eq 0 ]
  # Only {files} is removed; the '.' is a real arg the user chose to keep.
  [ "${output}" = "check ." ]
}

@test "cgw_strip_path_arg: multi-token args without '.' or {files} emit a stderr hint (G3)" {
  run --separate-stderr cgw_strip_path_arg "check src/"
  [ "${status}" -eq 0 ]
  [ "${output}" = "check src/" ]
  [[ "${stderr}" == *"put {files} where the scan target goes"* ]]
}

@test "cgw_strip_path_arg: no hint for '.', {files}, or single-token args (G3)" {
  run --separate-stderr cgw_strip_path_arg "check ."
  [ -z "${stderr}" ]
  run --separate-stderr cgw_strip_path_arg "check {files}"
  [ -z "${stderr}" ]
  run --separate-stderr cgw_strip_path_arg "check"
  [ -z "${stderr}" ]
}

# ── cgw_fill_path_placeholder() ───────────────────────────────────────────────

@test "cgw_fill_path_placeholder: substitutes {files} with default path '.'" {
  run cgw_fill_path_placeholder "check {files}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "check ." ]
}

@test "cgw_fill_path_placeholder: uses an explicit default path" {
  run cgw_fill_path_placeholder "format --check {files}" "src/"
  [ "${status}" -eq 0 ]
  [ "${output}" = "format --check src/" ]
}

@test "cgw_fill_path_placeholder: legacy args without {files} pass through" {
  run cgw_fill_path_placeholder "check ."
  [ "${status}" -eq 0 ]
  [ "${output}" = "check ." ]
}

# ── cgw_modified_files_for_lint() ─────────────────────────────────────────────

@test "cgw_modified_files_for_lint: returns empty for clean repo" {
  cd "${TEST_REPO_DIR}"
  run cgw_modified_files_for_lint
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "cgw_modified_files_for_lint: lists modified .py file" {
  cd "${TEST_REPO_DIR}"
  echo "print('hello')" > foo.py
  git add foo.py
  git commit -q -m "chore: add foo"
  echo "print('world')" >> foo.py
  run cgw_modified_files_for_lint
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"foo.py"* ]]
}

# ── cgw_run_lint_check() ──────────────────────────────────────────────────────

@test "cgw_run_lint_check: skips when CGW_SKIP_LINT=1" {
  CGW_SKIP_LINT=1 logfile=/dev/null run cgw_run_lint_check
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"skipped"* ]]
}

@test "cgw_run_lint_check: skips when CGW_LINT_CMD is empty" {
  CGW_LINT_CMD="" logfile=/dev/null run cgw_run_lint_check
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"skipped"* ]]
}

@test "cgw_run_lint_check: returns 0 when lint binary exits clean" {
  local fake_bin
  fake_bin="$(mktemp)"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_LINT_CMD='${fake_bin}'
    CGW_LINT_CHECK_ARGS=''
    CGW_LINT_EXCLUDES=''
    logfile='/dev/null'
    cgw_run_lint_check
  "
  [ "${status}" -eq 0 ]
  rm -f "${fake_bin}"
}

@test "cgw_run_lint_check: returns 1 when lint binary exits with errors" {
  local fake_bin
  fake_bin="$(mktemp)"
  printf '#!/usr/bin/env bash\necho "src/foo.py:1:1: E501 line too long"\nexit 1\n' > "${fake_bin}"
  chmod +x "${fake_bin}"
  CGW_LINT_CMD="${fake_bin}" CGW_LINT_CHECK_ARGS="" CGW_LINT_EXCLUDES="" logfile=/dev/null run cgw_run_lint_check
  [ "${status}" -eq 1 ]
  rm -f "${fake_bin}"
}

@test "A4: default ruff args honour extend-exclude for explicitly passed files" {
  command -v ruff >/dev/null 2>&1 || skip "ruff not installed"
  local work
  work="$(mktemp -d)"
  mkdir -p "${work}/gen" "${work}/src"
  printf '[tool.ruff]
extend-exclude = ["gen"]
' > "${work}/pyproject.toml"
  printf 'import os
' > "${work}/gen/bad.py"
  printf 'import os
' > "${work}/src/bad.py"
  run bash -c "
    cd '${work}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    unset CGW_LINT_CHECK_ARGS CGW_LINT_EXCLUDES CGW_LINT_CMD
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_NO_VENV=1 logfile=/dev/null
    cgw_run_lint_check gen/bad.py
  "
  local excluded_status="${status}"
  run bash -c "
    cd '${work}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    unset CGW_LINT_CHECK_ARGS CGW_LINT_EXCLUDES CGW_LINT_CMD
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_NO_VENV=1 logfile=/dev/null
    cgw_run_lint_check src/bad.py
  "
  local included_status="${status}"
  rm -rf "${work}"
  [ "${excluded_status}" -eq 0 ]
  [ "${included_status}" -ne 0 ]
}

@test "cgw_run_lint_check: preserves CGW_LINT_EXCLUDES when files are explicitly passed" {
  local fake_bin log
  fake_bin="$(mktemp)"
  log="$(mktemp)"
  printf '#!/usr/bin/env bash\necho "$@" > "%s"\nexit 0\n' "${log}" > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_LINT_CMD='${fake_bin}'
    CGW_LINT_CHECK_ARGS=''
    CGW_LINT_EXCLUDES='--extend-exclude gen'
    logfile='/dev/null'
    cgw_run_lint_check src/foo.py
  "
  [ "${status}" -eq 0 ]
  local args
  args="$(cat "${log}")"
  rm -f "${fake_bin}" "${log}"
  [[ "${args}" == *"--extend-exclude gen"* ]]
  [[ "${args}" == *"src/foo.py"* ]]
}

# ── cgw_run_format_check() ────────────────────────────────────────────────────

@test "cgw_run_format_check: returns 0 silently when CGW_FORMAT_CMD is empty" {
  CGW_FORMAT_CMD="" logfile=/dev/null run cgw_run_format_check
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "cgw_run_format_check: preserves CGW_FORMAT_EXCLUDES when files are explicitly passed" {
  local fake_bin log
  fake_bin="$(mktemp)"
  log="$(mktemp)"
  printf '#!/usr/bin/env bash\necho "$@" > "%s"\nexit 0\n' "${log}" > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_FORMAT_CMD='${fake_bin}'
    CGW_FORMAT_CHECK_ARGS=''
    CGW_FORMAT_EXCLUDES='--exclude gen'
    logfile='/dev/null'
    cgw_run_format_check src/foo.py
  "
  [ "${status}" -eq 0 ]
  local args
  args="$(cat "${log}")"
  rm -f "${fake_bin}" "${log}"
  [[ "${args}" == *"--exclude gen"* ]]
  [[ "${args}" == *"src/foo.py"* ]]
}

@test "cgw_run_format_check: returns 0 when format binary exits clean" {
  local fake_bin
  fake_bin="$(mktemp)"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_FORMAT_CMD='${fake_bin}'
    CGW_FORMAT_CHECK_ARGS=''
    CGW_FORMAT_EXCLUDES=''
    logfile='/dev/null'
    cgw_run_format_check
  "
  [ "${status}" -eq 0 ]
  rm -f "${fake_bin}"
}

@test "cgw_run_format_check: returns 1 when format binary reports failures" {
  local fake_bin
  fake_bin="$(mktemp)"
  printf '#!/usr/bin/env bash\necho "1 file would reformat"\nexit 1\n' > "${fake_bin}"
  chmod +x "${fake_bin}"
  CGW_FORMAT_CMD="${fake_bin}" CGW_FORMAT_CHECK_ARGS="" CGW_FORMAT_EXCLUDES="" logfile=/dev/null run cgw_run_format_check
  [ "${status}" -eq 1 ]
  rm -f "${fake_bin}"
}

# ── cgw_lint_files_diverging_from_index() ─────────────────────────────────────
# Backs the commit_enhanced.sh [3.5] congruence guard: the lint/format checks
# above validate the WORKING TREE, but `git commit` records the INDEX. This
# predicate detects when the two differ for a staged lint-eligible file. Each
# test spins up its own throwaway repo (see cgw_rev_count section) so real
# staged/disk git state never pollutes the shared file-scope repo.

@test "cgw_lint_files_diverging_from_index: emits the path when disk differs from the staged blob" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n#UNFORMATTED#\n' > \"\${tmp}/f.py\"
    git -C \"\${tmp}\" add f.py
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_lint_files_diverging_from_index; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "f.py" ]
}

@test "cgw_lint_files_diverging_from_index: emits nothing when staged content matches disk" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    git -C \"\${tmp}\" add f.py
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_lint_files_diverging_from_index; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 1 ]
  [ -z "${output}" ]
}

# ── cgw_lint_files_diverging_from_index: CRLF-in-index arbiter ───────────────
# Regression: `git hash-object` never reads the index. Once an index blob
# already contains CRLF, `git add` preserves it forever (convert.c:
# has_crlf_in_index), but hash-object still renormalizes to LF -- a permanent
# mismatch no re-stage can clear. These pin the index-aware arbiter that
# distinguishes that phantom from a real divergence.

@test "cgw_lint_files_diverging_from_index: CRLF-in-index file under autocrlf=true is not reported (phantom divergence)" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\r\n' > \"\${tmp}/f.py\"
    git -C \"\${tmp}\" add f.py
    git -C \"\${tmp}\" config core.autocrlf true
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    # Confirm the fixture is a genuine landmine: hash-object must disagree
    # with the index even though git itself considers the path clean.
    staged=\$(git rev-parse :f.py)
    disk=\$(git hash-object --path=f.py -- f.py)
    if [[ \"\${staged}\" == \"\${disk}\" ]]; then
      echo 'FIXTURE-NOT-A-LANDMINE'; rm -rf \"\${tmp}\"; exit 2
    fi
    git diff --quiet -- f.py || { echo 'FIXTURE-NOT-CLEAN'; rm -rf \"\${tmp}\"; exit 2; }
    cgw_lint_files_diverging_from_index; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 1 ]
  [ -z "${output}" ]
}

@test "cgw_lint_files_diverging_from_index: a real divergence under autocrlf=true is still reported" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\r\n' > \"\${tmp}/f.py\"
    git -C \"\${tmp}\" add f.py
    git -C \"\${tmp}\" config core.autocrlf true
    printf 'x = 2\r\n' > \"\${tmp}/f.py\"
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_lint_files_diverging_from_index; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "f.py" ]
}

@test "cgw_lint_files_diverging_from_index: a diff-blind (assume-unchanged) stale blob is still reported" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n#UNFORMATTED#\n' > \"\${tmp}/f.py\"
    git -C \"\${tmp}\" add f.py
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    git -C \"\${tmp}\" update-index --assume-unchanged f.py
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_lint_files_diverging_from_index; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "f.py" ]
}

# ── cgw_paths_diverging_from_index() ──────────────────────────────────────────
# The general core cgw_lint_files_diverging_from_index (above) now wraps.
# Exercises the stdin contract directly: mixed input, multi-path input, and
# the fail-closed "staged path missing from disk" branch that the lint-only
# wrapper's tests never reach (a lint-eligible file being deleted is covered
# end-to-end by commit_enhanced_staged_guard.bats' Mode 3 instead).

@test "cgw_paths_diverging_from_index: with mixed input, emits only the diverging path" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'a = 1\n' > \"\${tmp}/a.py\"
    printf 'b = 1\n' > \"\${tmp}/b.py\"
    git -C \"\${tmp}\" add a.py b.py
    printf 'a = 2\n' > \"\${tmp}/a.py\"
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    printf 'a.py\nb.py\n' | cgw_paths_diverging_from_index; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "a.py" ]
}

@test "cgw_paths_diverging_from_index: returns 1 and emits nothing when every input path matches the index" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'a = 1\n' > \"\${tmp}/a.py\"
    printf 'b = 1\n' > \"\${tmp}/b.py\"
    git -C \"\${tmp}\" add a.py b.py
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    printf 'a.py\nb.py\n' | cgw_paths_diverging_from_index; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 1 ]
  [ -z "${output}" ]
}

@test "cgw_paths_diverging_from_index: a staged path deleted from disk is reported (fails closed)" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'a = 1\n' > \"\${tmp}/a.py\"
    git -C \"\${tmp}\" add a.py
    rm \"\${tmp}/a.py\"
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    printf 'a.py\n' | cgw_paths_diverging_from_index; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "a.py" ]
}

# ── cgw_staged_paths_diverging_from_index() ───────────────────────────────────
# Unlike cgw_lint_files_diverging_from_index, this scopes to ALL staged paths,
# not just CGW_LINT_EXTENSIONS -- it backs commit_enhanced.sh's up-front
# partial-stage snapshot, which must catch a partially-staged .txt/.json/.md
# just as readily as a partially-staged .py.

@test "cgw_staged_paths_diverging_from_index: detects divergence in a staged file regardless of extension" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'line1\n' > \"\${tmp}/note.txt\"
    git -C \"\${tmp}\" add note.txt
    printf 'line1\nline2\n' > \"\${tmp}/note.txt\"
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_staged_paths_diverging_from_index; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "note.txt" ]
}

@test "cgw_staged_paths_diverging_from_index: emits nothing when every staged path matches disk" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/a.py\"
    printf 'line1\n' > \"\${tmp}/note.txt\"
    git -C \"\${tmp}\" add a.py note.txt
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_staged_paths_diverging_from_index; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 1 ]
  [ -z "${output}" ]
}

# ── cgw_validated_path_set() ──────────────────────────────────────────────────
# Backs the widened [3.5] congruence guard: this is the exact set of staged
# paths CGW's code-quality gate validated this run, so divergence outside it
# is ordinary partial staging CGW never inspected -- not a validation gap.
#
# The three tests below call with no argument, pinning the `${1:-0}` default
# ("markdown ran") for callers with no flag parser -- they rely on the
# CGW_SKIP_MD_LINT env clause alone, exactly like commit_enhanced.sh's own
# --skip-lint seeding path. The tests immediately below cover the explicit
# md_skipped argument and the lint-half "no code checker configured" gate
# added for PR #18's review fix.

@test "cgw_validated_path_set: includes staged lint-extension files and excludes .md when markdown lint is skipped" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    printf '# Title\n' > \"\${tmp}/f.md\"
    git -C \"\${tmp}\" add f.py f.md
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export CGW_SKIP_MD_LINT=1
    export CGW_MARKDOWNLINT_CMD='markdownlint'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_validated_path_set
    rm -rf \"\${tmp}\"
  "
  [ "${output}" = "f.py" ]
}

@test "cgw_validated_path_set: includes staged .md files when markdown lint genuinely runs" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    printf '# Title\n' > \"\${tmp}/f.md\"
    git -C \"\${tmp}\" add f.py f.md
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export CGW_SKIP_MD_LINT=0
    export CGW_MARKDOWNLINT_CMD='markdownlint'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_validated_path_set
    rm -rf \"\${tmp}\"
  "
  [ "${lines[0]}" = "f.py" ]
  [ "${lines[1]}" = "f.md" ]
}

@test "cgw_validated_path_set: excludes staged .md files when CGW_MARKDOWNLINT_CMD is empty even if not skipped" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    printf '# Title\n' > \"\${tmp}/f.md\"
    git -C \"\${tmp}\" add f.py f.md
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export CGW_SKIP_MD_LINT=0
    export CGW_MARKDOWNLINT_CMD=''
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_validated_path_set
    rm -rf \"\${tmp}\"
  "
  [ "${output}" = "f.py" ]
}

@test "cgw_validated_path_set: explicit md_skipped=1 excludes .md even when CGW_SKIP_MD_LINT=0 and CGW_MARKDOWNLINT_CMD is set" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    printf '# Title\n' > \"\${tmp}/f.md\"
    git -C \"\${tmp}\" add f.py f.md
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export CGW_SKIP_MD_LINT=0
    export CGW_MARKDOWNLINT_CMD='markdownlint'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_validated_path_set 1
    rm -rf \"\${tmp}\"
  "
  [ "${output}" = "f.py" ]
}

@test "cgw_validated_path_set: explicit md_skipped=0 still includes .md (argument is not inverted)" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    printf '# Title\n' > \"\${tmp}/f.md\"
    git -C \"\${tmp}\" add f.py f.md
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export CGW_SKIP_MD_LINT=0
    export CGW_MARKDOWNLINT_CMD='markdownlint'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_validated_path_set 0
    rm -rf \"\${tmp}\"
  "
  [ "${lines[0]}" = "f.py" ]
  [ "${lines[1]}" = "f.md" ]
}

@test "cgw_validated_path_set: returns exit status 0 when markdown is skipped (pipefail safety)" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    printf '# Title\n' > \"\${tmp}/f.md\"
    git -C \"\${tmp}\" add f.py f.md
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export CGW_SKIP_MD_LINT=0
    export CGW_MARKDOWNLINT_CMD='markdownlint'
    set -o pipefail
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_validated_path_set 1 > /dev/null; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_validated_path_set: excludes staged lint-extension files when both CGW_LINT_CMD and CGW_FORMAT_CMD are empty" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    printf '# Title\n' > \"\${tmp}/f.md\"
    git -C \"\${tmp}\" add f.py f.md
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export CGW_LINT_CMD=''
    export CGW_FORMAT_CMD=''
    export CGW_SKIP_MD_LINT=1
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_validated_path_set
    rm -rf \"\${tmp}\"
  "
  [ -z "${output}" ]
}

@test "cgw_validated_path_set: still includes staged lint-extension files when only CGW_FORMAT_CMD is configured (format-only run)" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    printf '# Title\n' > \"\${tmp}/f.md\"
    git -C \"\${tmp}\" add f.py f.md
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export CGW_LINT_CMD=''
    export CGW_FORMAT_CMD='ruff'
    export CGW_SKIP_MD_LINT=1
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_validated_path_set
    rm -rf \"\${tmp}\"
  "
  [ "${output}" = "f.py" ]
}

# ── cgw_crlf_in_index_files() ─────────────────────────────────────────────────

@test "cgw_crlf_in_index_files: emits a path whose index blob retains CRLF under autocrlf=true" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\r\n' > \"\${tmp}/f.py\"
    git -C \"\${tmp}\" add f.py
    git -C \"\${tmp}\" config core.autocrlf true
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_crlf_in_index_files
    rm -rf \"\${tmp}\"
  "
  [[ "${output}" == *"f.py"* ]]
}

@test "cgw_crlf_in_index_files: emits nothing when autocrlf is off (no conversion active)" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\r\n' > \"\${tmp}/f.py\"
    git -C \"\${tmp}\" add f.py
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_crlf_in_index_files; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ -z "${output}" ]
}

@test "cgw_crlf_in_index_files: emits nothing for a binary blob" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf true
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf '\x00\x01\xff\xfe' > \"\${tmp}/f.bin\"
    git -C \"\${tmp}\" add f.bin
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_crlf_in_index_files; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ -z "${output}" ]
}

# ── cgw_path_is_diff_blind() ───────────────────────────────────────────────────

@test "cgw_path_is_diff_blind: false for a normal tracked file" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    git -C \"\${tmp}\" add f.py
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_path_is_diff_blind f.py; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 1 ]
}

@test "cgw_path_is_diff_blind: true for an assume-unchanged file" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    git -C \"\${tmp}\" add f.py
    git -C \"\${tmp}\" update-index --assume-unchanged f.py
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_path_is_diff_blind f.py; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_path_is_diff_blind: true for a skip-worktree file" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    printf 'x = 1\n' > \"\${tmp}/f.py\"
    git -C \"\${tmp}\" add f.py
    git -C \"\${tmp}\" update-index --skip-worktree f.py
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_path_is_diff_blind f.py; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
}

# ── cgw_run_lint_fix() ────────────────────────────────────────────────────────

@test "cgw_run_lint_fix: skips when CGW_SKIP_LINT=1" {
  CGW_SKIP_LINT=1 logfile=/dev/null run cgw_run_lint_fix
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"skipped"* ]]
}

@test "cgw_run_lint_fix: returns 0 silently when both CMDs are empty" {
  CGW_LINT_CMD="" CGW_FORMAT_CMD="" logfile=/dev/null run cgw_run_lint_fix
  [ "${status}" -eq 0 ]
}

@test "cgw_run_lint_fix: returns 0 when lint binary exits clean" {
  local fake_bin
  fake_bin="$(mktemp)"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_LINT_CMD='${fake_bin}'
    CGW_FORMAT_CMD=''
    CGW_LINT_FIX_ARGS=''
    CGW_LINT_EXCLUDES=''
    logfile='/dev/null'
    cgw_run_lint_fix
  "
  [ "${status}" -eq 0 ]
  rm -f "${fake_bin}"
}

@test "cgw_run_lint_fix: returns 1 when lint binary exits with errors" {
  local fake_bin
  fake_bin="$(mktemp)"
  printf '#!/usr/bin/env bash\nexit 1\n' > "${fake_bin}"
  chmod +x "${fake_bin}"
  CGW_LINT_CMD="${fake_bin}" CGW_FORMAT_CMD="" CGW_LINT_FIX_ARGS="" CGW_LINT_EXCLUDES="" logfile=/dev/null run cgw_run_lint_fix
  [ "${status}" -eq 1 ]
  rm -f "${fake_bin}"
}

@test "cgw_run_lint_fix: preserves CGW_LINT_EXCLUDES and CGW_FORMAT_EXCLUDES when files are explicitly passed" {
  local fake_lint fake_fmt log_lint log_fmt
  fake_lint="$(mktemp)"
  fake_fmt="$(mktemp)"
  log_lint="$(mktemp)"
  log_fmt="$(mktemp)"
  printf '#!/usr/bin/env bash\necho "$@" > "%s"\nexit 0\n' "${log_lint}" > "${fake_lint}"
  printf '#!/usr/bin/env bash\necho "$@" > "%s"\nexit 0\n' "${log_fmt}" > "${fake_fmt}"
  chmod +x "${fake_lint}" "${fake_fmt}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_LINT_CMD='${fake_lint}'
    CGW_FORMAT_CMD='${fake_fmt}'
    CGW_LINT_FIX_ARGS=''
    CGW_FORMAT_FIX_ARGS=''
    CGW_LINT_EXCLUDES='--extend-exclude gen'
    CGW_FORMAT_EXCLUDES='--exclude gen'
    logfile='/dev/null'
    cgw_run_lint_fix src/foo.py
  "
  [ "${status}" -eq 0 ]
  local args_lint args_fmt
  args_lint="$(cat "${log_lint}")"
  args_fmt="$(cat "${log_fmt}")"
  rm -f "${fake_lint}" "${fake_fmt}" "${log_lint}" "${log_fmt}"
  [[ "${args_lint}" == *"--extend-exclude gen"* ]]
  [[ "${args_lint}" == *"src/foo.py"* ]]
  [[ "${args_fmt}" == *"--exclude gen"* ]]
  [[ "${args_fmt}" == *"src/foo.py"* ]]
}

# ── cgw_run_markdownlint_check() ──────────────────────────────────────────────

@test "cgw_run_markdownlint_check: skips when CGW_SKIP_MD_LINT=1" {
  CGW_SKIP_MD_LINT=1 logfile=/dev/null run cgw_run_markdownlint_check
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"skipped"* ]]
}

@test "cgw_run_markdownlint_check: returns 0 silently when CGW_MARKDOWNLINT_CMD is empty" {
  CGW_MARKDOWNLINT_CMD="" logfile=/dev/null run cgw_run_markdownlint_check
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "cgw_run_markdownlint_check: returns 0 when markdownlint exits clean" {
  local fake_bin
  fake_bin="$(mktemp)"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_MARKDOWNLINT_CMD='${fake_bin}'
    CGW_MARKDOWNLINT_ARGS=''
    logfile='/dev/null'
    cgw_run_markdownlint_check
  "
  [ "${status}" -eq 0 ]
  rm -f "${fake_bin}"
}

@test "cgw_run_markdownlint_check: returns 1 when markdownlint finds errors" {
  local fake_bin
  fake_bin="$(mktemp)"
  printf '#!/usr/bin/env bash\necho "README.md:5 MD013 line too long"\nexit 1\n' > "${fake_bin}"
  chmod +x "${fake_bin}"
  CGW_MARKDOWNLINT_CMD="${fake_bin}" CGW_MARKDOWNLINT_ARGS="" logfile=/dev/null run cgw_run_markdownlint_check
  [ "${status}" -eq 1 ]
  rm -f "${fake_bin}"
}

@test "cgw_run_markdownlint_check: returns 2 when tool exits non-zero with 0 matched lint errors (infrastructure crash)" {
  local fake_bin
  fake_bin="$(mktemp)"
  printf '#!/usr/bin/env bash\necho "SyntaxError: Invalid regular expression flags"\nexit 1\n' > "${fake_bin}"
  chmod +x "${fake_bin}"
  CGW_MARKDOWNLINT_CMD="${fake_bin}" CGW_MARKDOWNLINT_ARGS="" logfile=/dev/null run cgw_run_markdownlint_check
  [ "${status}" -eq 2 ]
  rm -f "${fake_bin}"
}

@test "cgw_run_markdownlint_check: returns 2 on zero-diagnostic failure without syntax error strings (e.g. false or silent exit 1)" {
  CGW_MARKDOWNLINT_CMD="false" CGW_MARKDOWNLINT_ARGS="" logfile=/dev/null run cgw_run_markdownlint_check
  [ "${status}" -eq 2 ]
}

# ── PATHS glob quoting + ARGS ordering regressions (Verification) ────────────
# Both bugs were latent in the mocked tests above (which never exercised a
# real glob or a real exclusion) and only surfaced when fix_lint.sh was run
# end-to-end against this repo's own docs during Verification.

@test "cgw_run_markdownlint_check: audit-mode PATHS glob is not locally expanded by bash" {
  # Without "shopt -s globstar", an unquoted "**/*.md" in the call expression
  # degrades to "*/*.md" (one directory deep only) and bash silently expands
  # it to real filenames before markdownlint-cli2 ever sees it -- passing a
  # partial, host-state-dependent file list instead of the literal glob.
  local fake_bin argv_log workdir
  fake_bin="$(mktemp)"
  argv_log="$(mktemp)"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\nexit 0\n' "${argv_log}" > "${fake_bin}"
  chmod +x "${fake_bin}"
  workdir="$(mktemp -d)"
  mkdir -p "${workdir}/onedeep"
  : > "${workdir}/onedeep/decoy.md"
  run bash -c "
    cd '${workdir}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_MARKDOWNLINT_CMD='${fake_bin}'
    CGW_MARKDOWNLINT_ARGS=''
    CGW_MARKDOWNLINT_PATHS='**/*.md'
    logfile='/dev/null'
    cgw_run_markdownlint_check
  "
  [ "${status}" -eq 0 ]
  run cat "${argv_log}"
  [[ "${output}" == *"**/*.md"* ]]
  [[ "${output}" != *"onedeep/decoy.md"* ]]
  rm -f "${fake_bin}" "${argv_log}"
  rm -rf "${workdir}"
}

@test "cgw_run_markdownlint_check: audit-mode ARGS exclusions are ordered after the PATHS glob" {
  # markdownlint-cli2 (globby) resolves glob args left-to-right: a "!X"
  # negation only removes matches already added by an earlier positive glob.
  # ARGS before PATHS silently stops excluding CLAUDE.md/MEMORY.md.
  local fake_bin argv_log
  fake_bin="$(mktemp)"
  argv_log="$(mktemp)"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\nexit 0\n' "${argv_log}" > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_MARKDOWNLINT_CMD='${fake_bin}'
    CGW_MARKDOWNLINT_ARGS='!CLAUDE.md'
    CGW_MARKDOWNLINT_PATHS='**/*.md'
    logfile='/dev/null'
    cgw_run_markdownlint_check
  "
  [ "${status}" -eq 0 ]
  run bash -c "grep -n . '${argv_log}'"
  local paths_line args_line
  paths_line=$(grep -n -x -F '**/*.md' "${argv_log}" | cut -d: -f1)
  args_line=$(grep -n -x -F '!CLAUDE.md' "${argv_log}" | cut -d: -f1)
  [ -n "${paths_line}" ]
  [ -n "${args_line}" ]
  [ "${paths_line}" -lt "${args_line}" ]
  rm -f "${fake_bin}" "${argv_log}"
}

@test "cgw_run_markdownlint_check: scoped-mode ARGS exclusions are ordered after the file list" {
  local fake_bin argv_log
  fake_bin="$(mktemp)"
  argv_log="$(mktemp)"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\nexit 0\n' "${argv_log}" > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_MARKDOWNLINT_CMD='${fake_bin}'
    CGW_MARKDOWNLINT_ARGS='!CLAUDE.md'
    logfile='/dev/null'
    cgw_run_markdownlint_check README.md
  "
  [ "${status}" -eq 0 ]
  local file_line args_line
  file_line=$(grep -n -x -F 'README.md' "${argv_log}" | cut -d: -f1)
  args_line=$(grep -n -x -F '!CLAUDE.md' "${argv_log}" | cut -d: -f1)
  [ -n "${file_line}" ]
  [ -n "${args_line}" ]
  [ "${file_line}" -lt "${args_line}" ]
  rm -f "${fake_bin}" "${argv_log}"
}

# ── cgw_run_markdownlint_fix() ─────────────────────────────────────────────────

@test "cgw_run_markdownlint_fix: skips when CGW_SKIP_MD_LINT=1" {
  CGW_SKIP_MD_LINT=1 logfile=/dev/null run cgw_run_markdownlint_fix
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"skipped"* ]]
}

@test "cgw_run_markdownlint_fix: returns 0 silently when CGW_MARKDOWNLINT_CMD is empty" {
  CGW_MARKDOWNLINT_CMD="" logfile=/dev/null run cgw_run_markdownlint_fix
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "cgw_run_markdownlint_fix: returns 0 when markdownlint exits clean" {
  local fake_bin
  fake_bin="$(mktemp)"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_MARKDOWNLINT_CMD='${fake_bin}'
    CGW_MARKDOWNLINT_ARGS=''
    CGW_MARKDOWNLINT_FIX_ARGS='--fix'
    logfile='/dev/null'
    cgw_run_markdownlint_fix
  "
  [ "${status}" -eq 0 ]
  rm -f "${fake_bin}"
}

@test "cgw_run_markdownlint_fix: returns 1 when unfixable errors remain" {
  local fake_bin
  fake_bin="$(mktemp)"
  printf '#!/usr/bin/env bash\necho "README.md:5 MD013 line too long"\nexit 1\n' > "${fake_bin}"
  chmod +x "${fake_bin}"
  CGW_MARKDOWNLINT_CMD="${fake_bin}" CGW_MARKDOWNLINT_ARGS="" CGW_MARKDOWNLINT_FIX_ARGS="--fix" logfile=/dev/null run cgw_run_markdownlint_fix
  [ "${status}" -eq 1 ]
  rm -f "${fake_bin}"
}

@test "cgw_run_markdownlint_fix: assembles ARGS + FIX_ARGS + explicit file list as argv" {
  local fake_bin argv_log
  fake_bin="$(mktemp)"
  argv_log="$(mktemp)"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\nexit 0\n' "${argv_log}" > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_MARKDOWNLINT_CMD='${fake_bin}'
    CGW_MARKDOWNLINT_ARGS='!CLAUDE.md'
    CGW_MARKDOWNLINT_FIX_ARGS='--fix'
    logfile='/dev/null'
    cgw_run_markdownlint_fix README.md docs/usage.md
  "
  [ "${status}" -eq 0 ]
  run cat "${argv_log}"
  [[ "${output}" == *"!CLAUDE.md"* ]]
  [[ "${output}" == *"--fix"* ]]
  [[ "${output}" == *"README.md"* ]]
  [[ "${output}" == *"docs/usage.md"* ]]
  # Explicit file-list mode must NOT fall back to the PATHS glob.
  [[ "${output}" != *"**/*.md"* ]]
  rm -f "${fake_bin}" "${argv_log}"
}

@test "cgw_run_markdownlint_fix: audit mode (no files) falls back to CGW_MARKDOWNLINT_PATHS glob" {
  local fake_bin argv_log
  fake_bin="$(mktemp)"
  argv_log="$(mktemp)"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\nexit 0\n' "${argv_log}" > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_MARKDOWNLINT_CMD='${fake_bin}'
    CGW_MARKDOWNLINT_ARGS=''
    CGW_MARKDOWNLINT_FIX_ARGS='--fix'
    CGW_MARKDOWNLINT_PATHS='**/*.md'
    logfile='/dev/null'
    cgw_run_markdownlint_fix
  "
  [ "${status}" -eq 0 ]
  run cat "${argv_log}"
  [[ "${output}" == *"**/*.md"* ]]
  rm -f "${fake_bin}" "${argv_log}"
}

@test "cgw_run_markdownlint_fix: word-splits a multi-token CGW_MARKDOWNLINT_CMD (B1, npx fallback shape)" {
  local fake_bin argv_log
  fake_bin="$(mktemp)"
  argv_log="$(mktemp)"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\nexit 0\n' "${argv_log}" > "${fake_bin}"
  chmod +x "${fake_bin}"
  # A literal, un-split "${fake_bin} --yes markdownlint-cli2" is not an
  # executable path -- exec would fail with status != 0 if B1 regressed.
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_MARKDOWNLINT_CMD='${fake_bin} --yes markdownlint-cli2'
    CGW_MARKDOWNLINT_ARGS=''
    CGW_MARKDOWNLINT_FIX_ARGS='--fix'
    logfile='/dev/null'
    cgw_run_markdownlint_fix README.md
  "
  [ "${status}" -eq 0 ]
  run cat "${argv_log}"
  [[ "${output}" == *"--yes"* ]]
  [[ "${output}" == *"markdownlint-cli2"* ]]
  [[ "${output}" == *"--fix"* ]]
  [[ "${output}" == *"README.md"* ]]
  rm -f "${fake_bin}" "${argv_log}"
}

# ── PATHS glob quoting + ARGS ordering regressions (Verification) ────────────
# Fix-side counterparts to the cgw_run_markdownlint_check regressions above.

@test "cgw_run_markdownlint_fix: audit-mode PATHS glob is not locally expanded by bash" {
  local fake_bin argv_log workdir
  fake_bin="$(mktemp)"
  argv_log="$(mktemp)"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\nexit 0\n' "${argv_log}" > "${fake_bin}"
  chmod +x "${fake_bin}"
  workdir="$(mktemp -d)"
  mkdir -p "${workdir}/onedeep"
  : > "${workdir}/onedeep/decoy.md"
  run bash -c "
    cd '${workdir}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_MARKDOWNLINT_CMD='${fake_bin}'
    CGW_MARKDOWNLINT_ARGS=''
    CGW_MARKDOWNLINT_FIX_ARGS='--fix'
    CGW_MARKDOWNLINT_PATHS='**/*.md'
    logfile='/dev/null'
    cgw_run_markdownlint_fix
  "
  [ "${status}" -eq 0 ]
  run cat "${argv_log}"
  [[ "${output}" == *"**/*.md"* ]]
  [[ "${output}" != *"onedeep/decoy.md"* ]]
  rm -f "${fake_bin}" "${argv_log}"
  rm -rf "${workdir}"
}

@test "cgw_run_markdownlint_fix: audit-mode ARGS exclusions are ordered after the PATHS glob" {
  local fake_bin argv_log
  fake_bin="$(mktemp)"
  argv_log="$(mktemp)"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\nexit 0\n' "${argv_log}" > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_MARKDOWNLINT_CMD='${fake_bin}'
    CGW_MARKDOWNLINT_ARGS='!CLAUDE.md'
    CGW_MARKDOWNLINT_FIX_ARGS='--fix'
    CGW_MARKDOWNLINT_PATHS='**/*.md'
    logfile='/dev/null'
    cgw_run_markdownlint_fix
  "
  [ "${status}" -eq 0 ]
  local paths_line args_line
  paths_line=$(grep -n -x -F '**/*.md' "${argv_log}" | cut -d: -f1)
  args_line=$(grep -n -x -F '!CLAUDE.md' "${argv_log}" | cut -d: -f1)
  [ -n "${paths_line}" ]
  [ -n "${args_line}" ]
  [ "${paths_line}" -lt "${args_line}" ]
  rm -f "${fake_bin}" "${argv_log}"
}

@test "cgw_run_markdownlint_fix: scoped-mode ARGS exclusions are ordered after the file list" {
  local fake_bin argv_log
  fake_bin="$(mktemp)"
  argv_log="$(mktemp)"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\nexit 0\n' "${argv_log}" > "${fake_bin}"
  chmod +x "${fake_bin}"
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_MARKDOWNLINT_CMD='${fake_bin}'
    CGW_MARKDOWNLINT_ARGS='!CLAUDE.md'
    CGW_MARKDOWNLINT_FIX_ARGS='--fix'
    logfile='/dev/null'
    cgw_run_markdownlint_fix README.md
  "
  [ "${status}" -eq 0 ]
  local file_line args_line
  file_line=$(grep -n -x -F 'README.md' "${argv_log}" | cut -d: -f1)
  args_line=$(grep -n -x -F '!CLAUDE.md' "${argv_log}" | cut -d: -f1)
  [ -n "${file_line}" ]
  [ -n "${args_line}" ]
  [ "${file_line}" -lt "${args_line}" ]
  rm -f "${fake_bin}" "${argv_log}"
}

# ── cgw_confirm() ─────────────────────────────────────────────────────────────

# ADR-0008 regression: with stdin closed and no flag, cgw_confirm read EOF and returned 1
# for every policy (accept, abort, literal-token accept): a silent no-op.
_confirm_no_tty() {
  run --separate-stderr bash -c "
    unset CGW_NON_INTERACTIVE CLAUDE_GIT_NON_INTERACTIVE
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_confirm 'Do X?' $*
  " </dev/null
}

@test "cgw_confirm: no TTY, no flag, policy accept returns 0" {
  _confirm_no_tty --non-interactive accept
  [ "${status}" -eq 0 ]
}

@test "cgw_confirm: no TTY, no flag, policy abort exits 1 with the non-interactive message" {
  _confirm_no_tty --non-interactive abort
  [ "${status}" -eq 1 ]
  [[ "${stderr}" == *"[!] non-interactive: 'Do X?' requires confirmation"* ]]
}

@test "cgw_confirm: no TTY, no flag, literal-token accept returns 0" {
  _confirm_no_tty --literal-token ROLLBACK --non-interactive accept
  [ "${status}" -eq 0 ]
}

@test "cgw_confirm: no TTY, no flag, policy deny returns 1" {
  _confirm_no_tty --non-interactive deny
  [ "${status}" -eq 1 ]
  [[ "${stderr}" != *"[WARN]"* ]]
}

@test "cgw_confirm: forced prompts (CGW_NON_INTERACTIVE=0) warn on EOF and return 1" {
  run --separate-stderr bash -c "
    export CGW_NON_INTERACTIVE=0
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_confirm 'Do X?' --default yes --non-interactive accept
  " </dev/null
  [ "${status}" -eq 1 ]
  [[ "${stderr}" == *"[WARN] no answer on stdin (not a terminal) -- treated as no"* ]]
}

# A piped answer is ignored when the no-TTY rule set the flag; cgw_confirm says so
# on stderr. Agent shells (stdin on /dev/null) and an env-set flag stay silent.
# The answer is piped into the bash process itself, so _config.sh sees the pipe
# when it is sourced, as in a real run (and the bats terminal does not leak in).
# $1 = "" (CGW_NON_INTERACTIVE unset), "1" (set in the env) or "flag" (the
# script's --non-interactive flag, via cgw_set_non_interactive); the rest =
# cgw_confirm options.
_pipe_answer_into_bash() {
  printf 'no\n' | bash -c "$1"
}

_confirm_piped() {
  local ni="$1"
  shift
  run --separate-stderr _pipe_answer_into_bash "
    unset CGW_NON_INTERACTIVE CLAUDE_GIT_NON_INTERACTIVE
    [[ '${ni}' == 1 ]] && export CGW_NON_INTERACTIVE=1
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    [[ '${ni}' == flag ]] && cgw_set_non_interactive
    cgw_confirm 'Do X?' $*
  "
}

@test "cgw_confirm: piped answer with no TTY, accept policy, prints the ignored notice" {
  _confirm_piped "" --non-interactive accept
  [ "${status}" -eq 0 ]
  [[ "${stderr}" == *"[INFO] stdin is not a terminal: piped answer ignored, proceeding (Do X?)"* ]]
  [[ "${stderr}" == *"CGW_NON_INTERACTIVE=0"* ]]
}

@test "cgw_confirm: piped answer with no TTY, deny policy, prints the declined notice" {
  _confirm_piped "" --non-interactive deny
  [ "${status}" -eq 1 ]
  [[ "${stderr}" == *"[INFO] stdin is not a terminal: piped answer ignored, declined (Do X?)"* ]]
}

@test "cgw_confirm: stdin on /dev/null with no TTY prints no notice (agent shells)" {
  _confirm_no_tty --non-interactive accept
  [ "${status}" -eq 0 ]
  [[ "${stderr}" != *"piped answer ignored"* ]]
}

@test "cgw_confirm: piped answer with CGW_NON_INTERACTIVE=1 from the env prints no notice" {
  _confirm_piped 1 --non-interactive accept
  [ "${status}" -eq 0 ]
  [[ "${stderr}" != *"piped answer ignored"* ]]
}

# stdin in `while read ...; do <script> --yes; done < list` is loop data: an
# explicit flag is as quiet as the env value.
@test "cgw_confirm: piped answer with an explicit --non-interactive flag prints no notice" {
  _confirm_piped flag --non-interactive accept
  [ "${status}" -eq 0 ]
  [[ "${stderr}" != *"piped answer ignored"* ]]
}

@test "flag parsers turn on non-interactive mode only through cgw_set_non_interactive" {
  run grep -n -E '(^[[:space:]]*|\)[[:space:]]+)CGW_NON_INTERACTIVE=1([[:space:]]*;;|[[:space:]]*$)' \
    "${CGW_PROJECT_ROOT}"/scripts/git/*.sh
  # _config.sh (legacy env mapping, no-TTY rule) and the helper itself are the only ones.
  [[ "$(printf '%s\n' "${output}" | grep -v -e '/_config.sh:' -e '/_common.sh:')" == "" ]]
}

@test "no-TTY detection lives only in _config.sh (ADR-0008)" {
  run grep -l -e '! -t 0' -e '-t 0 \]\]' "${CGW_PROJECT_ROOT}"/scripts/git/*.sh
  [ "${output}" == "${CGW_PROJECT_ROOT}/scripts/git/_config.sh" ]
}

@test "cgw_confirm: 'yes' returns 0" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'yes' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?'
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_confirm: 'no' returns 1" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'no' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?'
  "
  [ "${status}" -eq 1 ]
}

@test "cgw_confirm: 'y' returns 0 (abbreviated yes)" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'y' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?'
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_confirm: 'Y' returns 0 (uppercase abbreviated yes)" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'Y' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?'
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_confirm: 'YES' returns 0 (uppercase yes)" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'YES' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?'
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_confirm: 'Yes' returns 0 (mixed-case yes)" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'Yes' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?'
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_confirm: 'n' returns 1 (abbreviated no)" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'n' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?'
  "
  [ "${status}" -eq 1 ]
}

@test "cgw_confirm: 'N' returns 1 (uppercase abbreviated no)" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'N' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?'
  "
  [ "${status}" -eq 1 ]
}

@test "cgw_confirm: 'NO' returns 1 (uppercase no)" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'NO' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?'
  "
  [ "${status}" -eq 1 ]
}

@test "cgw_confirm: unknown input with --default yes returns 0 (falls back to default)" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'maybe' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?' --default yes
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_confirm: unknown input with --default no returns 1 (falls back to default)" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'maybe' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?' --default no
  "
  [ "${status}" -eq 1 ]
}

@test "cgw_confirm: --default yes empty input returns 0" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo '' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?' --default yes
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_confirm: --default no empty input returns 1" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo '' | CGW_NON_INTERACTIVE=0 cgw_confirm 'Continue?' --default no
  "
  [ "${status}" -eq 1 ]
}

@test "cgw_confirm: --literal-token FORCE with matching token returns 0" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'FORCE' | CGW_NON_INTERACTIVE=0 cgw_confirm \"Type 'FORCE' to confirm\" --literal-token FORCE
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_confirm: --literal-token FORCE with wrong case returns 1" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    echo 'force' | CGW_NON_INTERACTIVE=0 cgw_confirm \"Type 'FORCE' to confirm\" --literal-token FORCE
  "
  [ "${status}" -eq 1 ]
}

@test "cgw_confirm: CGW_NON_INTERACTIVE=1 with abort policy exits 1" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_NON_INTERACTIVE=1 cgw_confirm 'Continue?' --non-interactive abort
  "
  [ "${status}" -eq 1 ]
}

@test "cgw_confirm: CGW_NON_INTERACTIVE=1 with accept policy returns 0" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_NON_INTERACTIVE=1 cgw_confirm 'Continue?' --non-interactive accept
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_confirm: CGW_NON_INTERACTIVE=1 with deny policy returns 1" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    CGW_NON_INTERACTIVE=1 cgw_confirm 'Continue?' --non-interactive deny
  " 2>/dev/null
  [ "${status}" -eq 1 ]
}

# ── validate_branch_pair() ────────────────────────────────────────────────────
# check-ref-format validates string shape only, not branch existence, so these
# don't need a throwaway repo.

@test "validate_branch_pair: empty source gives an actionable error, not a cryptic ref-format failure" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    validate_branch_pair '' main
  " 2>&1
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"No source branch configured"* ]]
  [[ "${output}" == *"--source"* ]]
}

@test "validate_branch_pair: same source and target still errors" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    validate_branch_pair main main
  " 2>&1
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Source and target branch are the same"* ]]
}

# ── cgw_run_pre_op_validation() ───────────────────────────────────────────────
# Each test spins up its own throwaway repo (PROJECT_ROOT) while SCRIPT_DIR stays
# pointed at the real scripts/git/ so _common.sh and the real validate_branches.sh
# are exercised for real, not stubbed.

@test "cgw_run_pre_op_validation: returns 0 and prints the derived pass message on a clean two-branch repo" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    git -C \"\${tmp}\" checkout --quiet -b main
    git -C \"\${tmp}\" commit --quiet --allow-empty -m init
    git -C \"\${tmp}\" checkout --quiet -b dev
    git -C \"\${tmp}\" commit --quiet --allow-empty -m devcommit
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT=\"\${tmp}\"
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    logf=\"\${tmp}/log.txt\"
    cgw_run_pre_op_validation merge dev main \"\${logf}\"; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PRE-MERGE VALIDATION"* ]]
  [[ "${output}" == *"Pre-merge validation passed"* ]]
}

@test "cgw_run_pre_op_validation: derives section name and messages from op_label" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    git -C \"\${tmp}\" checkout --quiet -b main
    git -C \"\${tmp}\" commit --quiet --allow-empty -m init
    git -C \"\${tmp}\" checkout --quiet -b dev
    git -C \"\${tmp}\" commit --quiet --allow-empty -m devcommit
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT=\"\${tmp}\"
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    logf=\"\${tmp}/log.txt\"
    cgw_run_pre_op_validation cherry-pick dev main \"\${logf}\"; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PRE-CHERRY-PICK VALIDATION"* ]]
  [[ "${output}" == *"Pre-cherry-pick validation passed"* ]]
}

@test "cgw_run_pre_op_validation: returns 1 and prints abort message when validate_branches.sh fails" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    git -C \"\${tmp}\" checkout --quiet -b main
    git -C \"\${tmp}\" commit --quiet --allow-empty -m init
    git -C \"\${tmp}\" checkout --quiet -b dev
    git -C \"\${tmp}\" commit --quiet --allow-empty -m devcommit
    echo dirty > \"\${tmp}/dirty.txt\"
    git -C \"\${tmp}\" add dirty.txt
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT=\"\${tmp}\"
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    logf=\"\${tmp}/log.txt\"
    cgw_run_pre_op_validation merge dev main \"\${logf}\" 2>&1; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"[FAIL] Validation failed - aborting merge"* ]]
}

# ── cgw_rev_count() ────────────────────────────────────────────────────────────
# Each test spins up its own throwaway repo so results are independent of
# commits accumulated by earlier tests in the shared file-scope repo.

@test "cgw_rev_count: tip 1 ahead of base returns 1" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    echo x > \"\${tmp}/f\" && git -C \"\${tmp}\" add f
    git -C \"\${tmp}\" commit --quiet -m 'init'
    git -C \"\${tmp}\" checkout --quiet -b main 2>/dev/null || \
      git -C \"\${tmp}\" branch -m main 2>/dev/null || true
    git -C \"\${tmp}\" checkout --quiet -b dev
    echo y >> \"\${tmp}/f\" && git -C \"\${tmp}\" add f
    git -C \"\${tmp}\" commit --quiet -m 'dev'
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_rev_count main dev); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"; exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "1" ]
}

@test "cgw_rev_count: base not ahead of tip returns 0" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    echo x > \"\${tmp}/f\" && git -C \"\${tmp}\" add f
    git -C \"\${tmp}\" commit --quiet -m 'init'
    git -C \"\${tmp}\" checkout --quiet -b main 2>/dev/null || \
      git -C \"\${tmp}\" branch -m main 2>/dev/null || true
    git -C \"\${tmp}\" checkout --quiet -b dev
    echo y >> \"\${tmp}/f\" && git -C \"\${tmp}\" add f
    git -C \"\${tmp}\" commit --quiet -m 'dev'
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_rev_count dev main); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"; exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "0" ]
}

@test "cgw_rev_count: same ref returns 0" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    echo x > \"\${tmp}/f\" && git -C \"\${tmp}\" add f
    git -C \"\${tmp}\" commit --quiet -m 'init'
    git -C \"\${tmp}\" checkout --quiet -b main 2>/dev/null || \
      git -C \"\${tmp}\" branch -m main 2>/dev/null || true
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_rev_count main main); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"; exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "0" ]
}

@test "cgw_rev_count: bad base ref exits non-zero" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    echo x > \"\${tmp}/f\" && git -C \"\${tmp}\" add f
    git -C \"\${tmp}\" commit --quiet -m 'init'
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_rev_count nonexistent HEAD 2>/dev/null; ec=\$?
    rm -rf \"\${tmp}\"; exit \${ec}
  "
  [ "${status}" -ne 0 ]
}

@test "cgw_rev_count: bad tip ref exits non-zero" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" config core.autocrlf false
    git -C \"\${tmp}\" config user.email t@t.com
    git -C \"\${tmp}\" config user.name T
    echo x > \"\${tmp}/f\" && git -C \"\${tmp}\" add f
    git -C \"\${tmp}\" commit --quiet -m 'init'
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_rev_count HEAD nonexistent 2>/dev/null; ec=\$?
    rm -rf \"\${tmp}\"; exit \${ec}
  "
  [ "${status}" -ne 0 ]
}

# ── cgw_remote_reachable() and cgw_remote_branch_exists() ─────────────────────

@test "cgw_remote_reachable: reachable remote returns 0" {
  run bash -c "
    tmp=\$(mktemp -d)
    bare=\"\${tmp}/remote.git\"
    repo=\"\${tmp}/repo\"
    git init --bare --quiet \"\${bare}\"
    git init --quiet \"\${repo}\"
    git -C \"\${repo}\" config core.autocrlf false
    git -C \"\${repo}\" config user.email t@t.com
    git -C \"\${repo}\" config user.name T
    echo x > \"\${repo}/f\"
    git -C \"\${repo}\" add f
    git -C \"\${repo}\" commit --quiet -m 'init'
    git -C \"\${repo}\" remote add origin \"\${bare}\"
    git -C \"\${repo}\" push --quiet origin HEAD:main
    cd \"\${repo}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_remote_reachable origin; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
}

@test "cgw_remote_reachable: unknown remote exits non-zero" {
  run cgw_remote_reachable "no-such-remote"
  [ "${status}" -ne 0 ]
}

@test "cgw_remote_branch_exists: existing branch returns 0" {
  run bash -c "
    tmp=\$(mktemp -d)
    bare=\"\${tmp}/remote.git\"
    repo=\"\${tmp}/repo\"
    git init --bare --quiet \"\${bare}\"
    git init --quiet \"\${repo}\"
    git -C \"\${repo}\" config core.autocrlf false
    git -C \"\${repo}\" config user.email t@t.com
    git -C \"\${repo}\" config user.name T
    echo x > \"\${repo}/f\"
    git -C \"\${repo}\" add f
    git -C \"\${repo}\" commit --quiet -m 'init'
    git -C \"\${repo}\" remote add origin \"\${bare}\"
    git -C \"\${repo}\" push --quiet origin HEAD:main
    cd \"\${repo}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_remote_branch_exists origin main; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
}

# ── cgw_default_branch() ──────────────────────────────────────────────────────
# Each test uses its own throwaway repo + real bare remote (matching the
# cgw_remote_reachable/cgw_remote_branch_exists style below) rather than the
# shared TEST_REPO_DIR, which has no "origin" remote configured at all
# (setup_file uses setup_file_create_test_repo, not the _with_remote variant).

@test "cgw_default_branch: falls back to CGW_TARGET_BRANCH when origin/HEAD is unset" {
  # `remote add` + `push` (unlike `git clone`) never populates origin/HEAD.
  run bash -c "
    tmp=\$(mktemp -d)
    bare=\"\${tmp}/remote.git\"
    repo=\"\${tmp}/repo\"
    git init --bare --quiet \"\${bare}\"
    git init --quiet \"\${repo}\"
    git -C \"\${repo}\" config core.autocrlf false
    git -C \"\${repo}\" config user.email t@t.com
    git -C \"\${repo}\" config user.name T
    echo x > \"\${repo}/f\" && git -C \"\${repo}\" add f
    git -C \"\${repo}\" commit --quiet -m init
    git -C \"\${repo}\" checkout --quiet -b main 2>/dev/null || \
      git -C \"\${repo}\" branch -m main 2>/dev/null || true
    git -C \"\${repo}\" remote add origin \"\${bare}\"
    git -C \"\${repo}\" push --quiet --set-upstream origin main
    cd \"\${repo}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT=\"\${repo}\"
    export CGW_TARGET_BRANCH=main
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_default_branch); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"; exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "main" ]
}

@test "cgw_default_branch: uses origin/HEAD when set, ignoring CGW_TARGET_BRANCH" {
  run bash -c "
    tmp=\$(mktemp -d)
    bare=\"\${tmp}/remote.git\"
    repo=\"\${tmp}/repo\"
    git init --bare --quiet \"\${bare}\"
    git init --quiet \"\${repo}\"
    git -C \"\${repo}\" config core.autocrlf false
    git -C \"\${repo}\" config user.email t@t.com
    git -C \"\${repo}\" config user.name T
    echo x > \"\${repo}/f\" && git -C \"\${repo}\" add f
    git -C \"\${repo}\" commit --quiet -m init
    git -C \"\${repo}\" checkout --quiet -b main 2>/dev/null || \
      git -C \"\${repo}\" branch -m main 2>/dev/null || true
    git -C \"\${repo}\" remote add origin \"\${bare}\"
    git -C \"\${repo}\" push --quiet --set-upstream origin main
    git -C \"\${repo}\" remote set-head origin main
    cd \"\${repo}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT=\"\${repo}\"
    export CGW_TARGET_BRANCH=bogus-default
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_default_branch); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"; exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "main" ]
}

@test "cgw_default_branch: --refresh resolves via a reachable local bare remote" {
  run bash -c "
    tmp=\$(mktemp -d)
    bare=\"\${tmp}/remote.git\"
    repo=\"\${tmp}/repo\"
    git init --bare --quiet \"\${bare}\"
    git init --quiet \"\${repo}\"
    git -C \"\${repo}\" config core.autocrlf false
    git -C \"\${repo}\" config user.email t@t.com
    git -C \"\${repo}\" config user.name T
    echo x > \"\${repo}/f\" && git -C \"\${repo}\" add f
    git -C \"\${repo}\" commit --quiet -m init
    git -C \"\${repo}\" checkout --quiet -b main 2>/dev/null || \
      git -C \"\${repo}\" branch -m main 2>/dev/null || true
    git -C \"\${repo}\" remote add origin \"\${bare}\"
    git -C \"\${repo}\" push --quiet --set-upstream origin main
    cd \"\${repo}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT=\"\${repo}\"
    export CGW_TARGET_BRANCH=main
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_default_branch --refresh); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"; exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "main" ]
}

# ── cgw_require_gh() ──────────────────────────────────────────────────────────

@test "cgw_require_gh: returns 1 and prints install hint when gh is not on PATH" {
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    PATH='/usr/bin:/bin'
    cgw_require_gh
  "
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"gh"* ]] || [[ "${output}" == *"install"* ]]
}

@test "cgw_require_gh: returns 1 when gh is present but not authenticated" {
  TEST_TMPDIR="$(mktemp -d)"
  setup_mock_bin
  install_mock_gh_no_auth
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_require_gh
  "
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"auth"* ]] || [[ "${output}" == *"login"* ]]
  rm -rf "${TEST_TMPDIR}"
}

@test "cgw_require_gh: returns 0 when gh is present and authenticated" {
  TEST_TMPDIR="$(mktemp -d)"
  setup_mock_bin
  install_mock_gh
  run bash -c "
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_require_gh
  "
  [ "${status}" -eq 0 ]
  rm -rf "${TEST_TMPDIR}"
}

# ── cgw_remote_branch_exists() ────────────────────────────────────────────────

@test "cgw_remote_branch_exists: missing branch exits non-zero" {
  run bash -c "
    tmp=\$(mktemp -d)
    bare=\"\${tmp}/remote.git\"
    repo=\"\${tmp}/repo\"
    git init --bare --quiet \"\${bare}\"
    git init --quiet \"\${repo}\"
    git -C \"\${repo}\" config core.autocrlf false
    git -C \"\${repo}\" config user.email t@t.com
    git -C \"\${repo}\" config user.name T
    echo x > \"\${repo}/f\"
    git -C \"\${repo}\" add f
    git -C \"\${repo}\" commit --quiet -m 'init'
    git -C \"\${repo}\" remote add origin \"\${bare}\"
    git -C \"\${repo}\" push --quiet origin HEAD:main
    cd \"\${repo}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_remote_branch_exists origin nonexistent-branch; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -ne 0 ]
}

# ── cgw_remote_owner_repo() ────────────────────────────────────────────────────
# Uses `git config --get remote.<remote>.url`, which does NOT need the remote
# to be reachable or even valid -- only configured. No bare remote needed.

@test "cgw_remote_owner_repo: https github.com URL parses owner/repo" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" remote add origin 'https://github.com/forkni/claude-git-workflow.git'
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_remote_owner_repo origin); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "forkni/claude-git-workflow" ]
}

@test "cgw_remote_owner_repo: https URL without .git suffix parses owner/repo" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" remote add origin 'https://github.com/forkni/claude-git-workflow'
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_remote_owner_repo origin); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "forkni/claude-git-workflow" ]
}

@test "cgw_remote_owner_repo: https URL with trailing slash parses owner/repo" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" remote add origin 'https://github.com/forkni/claude-git-workflow/'
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_remote_owner_repo origin); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "forkni/claude-git-workflow" ]
}

@test "cgw_remote_owner_repo: git@ SSH URL parses owner/repo" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" remote add origin 'git@github.com:forkni/claude-git-workflow.git'
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_remote_owner_repo origin); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "forkni/claude-git-workflow" ]
}

@test "cgw_remote_owner_repo: ssh:// git@ URL parses owner/repo" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" remote add origin 'ssh://git@github.com/forkni/claude-git-workflow.git'
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_remote_owner_repo origin); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "forkni/claude-git-workflow" ]
}

# ── cgw_remote_owner_repo() -- URL-shape matrix ───────────────────────────────
# Uses env-config (GIT_CONFIG_COUNT / GIT_CONFIG_KEY_n / GIT_CONFIG_VALUE_n,
# git >= 2.31) instead of `git remote add` -- these vars inject a synthetic
# config source that `git config --get` reads without touching the
# filesystem, so no mktemp/git-init/rm-rf per case. Confirmed to work through
# bats' `run` (env-prefix on the command reaches child `git` processes started
# by the sourced function). The remote name "cgwtest" exists in no real
# config, local or global. This is a regression net for a specific defect:
# the old parser matched whole-URL shapes with three special-cased regexes
# and silently mis-parsed or rejected every URL shape nobody enumerated.
@test "cgw_remote_owner_repo: URL-shape and precedence matrix" {
  local label url push expected got
  # label|expected|url|pushurl(optional)
  local -a cases=(
    "ssh:// with explicit port|owner/repo|ssh://git@github.com:22/owner/repo.git|"
    "https with trailing slash after .git|owner/repo|https://github.com/owner/repo.git/|"
    "https with two trailing slashes|owner/repo|https://github.com/owner/repo.git//|"
    "ssh over 443 (ssh.github.com)|owner/repo|ssh://git@ssh.github.com:443/owner/repo.git|"
    "https tokenised userinfo|owner/repo|https://x-access-token:ghs_AbC@github.com/owner/repo.git|"
    "https host uppercase|owner/repo|https://GitHub.com/owner/repo.git|"
    "scp-like with leading slash in path|owner/repo|git@github.com:/owner/repo.git|"
    "git:// protocol|owner/repo|git://github.com/owner/repo.git|"
    "repo name containing dots|owner/repo.github.io|https://github.com/owner/repo.github.io.git|"
    "hyphenated owner, underscored repo|my-org/my_repo.v2|git@github.com:my-org/my_repo.v2.git|"
    "dotfile repo name|owner/.github|https://github.com/owner/.github|"
    "pushurl takes precedence over url|owner/repo|https://gitlab.com/other/mirror.git|https://github.com/owner/repo.git"
    "placeholder pushurl (no_push) falls back to url|owner/repo|https://github.com/owner/repo.git|no_push"
    "deep path is not a repo, not silently truncated|FAIL|https://github.com/owner/repo/pull/5|"
    "empty owner segment|FAIL|https://github.com//repo.git|"
    "owner starts with hyphen (argv-injection guard)|FAIL|https://github.com/-evil/repo|"
    "query string|FAIL|https://github.com/owner/repo.git?x=1|"
    "fragment|FAIL|https://github.com/owner/repo#frag|"
    "embedded space|FAIL|https://github.com/owner/re po|"
    "embedded semicolon|FAIL|https://github.com/owner/repo;whoami|"
    "host suffix spoof|FAIL|https://github.com.evil.tld/owner/repo.git|"
    "host prefix spoof|FAIL|https://evilgithub.com/owner/repo.git|"
    "userinfo host spoof|FAIL|https://github.com@evil.tld/owner/repo.git|"
    "unsupported scheme|FAIL|ftp://github.com/owner/repo.git|"
  )
  for c in "${cases[@]}"; do
    IFS='|' read -r label expected url push <<<"${c}"
    if [[ -n "${push}" ]]; then
      GIT_CONFIG_COUNT=2 \
        GIT_CONFIG_KEY_0=remote.cgwtest.url GIT_CONFIG_VALUE_0="${url}" \
        GIT_CONFIG_KEY_1=remote.cgwtest.pushurl GIT_CONFIG_VALUE_1="${push}" \
        run cgw_remote_owner_repo cgwtest
    else
      GIT_CONFIG_COUNT=1 \
        GIT_CONFIG_KEY_0=remote.cgwtest.url GIT_CONFIG_VALUE_0="${url}" \
        run cgw_remote_owner_repo cgwtest
    fi
    if [[ "${expected}" == "FAIL" ]]; then
      if [[ "${status}" -eq 0 ]]; then
        echo "FAILED CASE: ${label} -- url=${url} -- expected non-zero exit, got 0 with output '${output}'"
        return 1
      fi
    else
      got="${output}"
      if [[ "${status}" -ne 0 ]] || [[ "${got}" != "${expected}" ]]; then
        echo "FAILED CASE: ${label} -- url=${url} push=${push} -- expected '${expected}', got status=${status} output='${got}'"
        return 1
      fi
    fi
  done
}

@test "cgw_remote_owner_repo: non-github.com host returns 1" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" remote add origin 'https://gitlab.com/forkni/claude-git-workflow.git'
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_remote_owner_repo origin; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -ne 0 ]
}

@test "cgw_remote_owner_repo: unknown remote returns 1" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    cgw_remote_owner_repo no-such-remote; ec=\$?
    rm -rf \"\${tmp}\"
    exit \${ec}
  "
  [ "${status}" -ne 0 ]
}

@test "cgw_remote_owner_repo: reports raw configured URL, ignoring insteadOf rewrites" {
  run bash -c "
    tmp=\$(mktemp -d)
    git init --quiet \"\${tmp}\"
    git -C \"\${tmp}\" remote add origin 'https://github.com/forkni/claude-git-workflow.git'
    git -C \"\${tmp}\" config 'url./some/local/mirror.insteadOf' 'https://github.com/forkni/claude-git-workflow.git'
    cd \"\${tmp}\"
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'
    out=\$(cgw_remote_owner_repo origin); ec=\$?
    rm -rf \"\${tmp}\"
    echo \"\${out}\"
    exit \${ec}
  "
  [ "${status}" -eq 0 ]
  [ "${output}" = "forkni/claude-git-workflow" ]
}

# ── cgw_remote_branch_exists() -- raw exit-code contract ──────────────────────
# push_validated.sh's force-with-lease guard depends on being able to tell
# "confirmed absent" (2) apart from "probe failed" (any other non-zero, e.g.
# 128 for an unreachable remote) -- collapsing both into a boolean would let a
# transient probe failure silently downgrade the lease. All three offline,
# using the local repo itself as the "remote".

@test "cgw_remote_branch_exists: exit code is 0 for a present branch" {
  run cgw_remote_branch_exists "${TEST_REPO_DIR}" "main"
  [ "${status}" -eq 0 ]
}

@test "cgw_remote_branch_exists: exit code is 2 for a genuinely absent branch" {
  run cgw_remote_branch_exists "${TEST_REPO_DIR}" "definitely-does-not-exist-branch"
  [ "${status}" -eq 2 ]
}

@test "cgw_remote_branch_exists: exit code is not 0 or 2 when the remote path itself doesn't exist" {
  run cgw_remote_branch_exists "${TEST_REPO_DIR}/no-such-remote-path" "main"
  [ "${status}" -ne 0 ]
  [ "${status}" -ne 2 ]
}

# ── cgw_lint_plan() ──────────────────────────────────────────────────────────

@test "cgw_lint_plan: check mode with all tools configured produces 4 run entries" {
  CGW_LINT_CMD="ruff" CGW_FORMAT_CMD="ruff" CGW_TYPECHECK_CMD="mypy" CGW_MARKDOWNLINT_CMD="markdownlint-cli2" \
    run cgw_lint_plan check
  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "lint:run:configured" ]
  [ "${lines[1]}" = "format:run:configured" ]
  [ "${lines[2]}" = "typecheck:run:configured" ]
  [ "${lines[3]}" = "markdown:run:configured" ]
}

@test "cgw_lint_plan: check mode with --skip-lint umbrella skip" {
  CGW_LINT_CMD="ruff" CGW_FORMAT_CMD="ruff" CGW_TYPECHECK_CMD="mypy" CGW_MARKDOWNLINT_CMD="markdownlint-cli2" \
    run cgw_lint_plan check --skip-lint
  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "lint:skip:--skip-lint" ]
  [ "${lines[1]}" = "format:skip:--skip-lint" ]
  [ "${lines[2]}" = "typecheck:skip:--skip-lint" ]
  [ "${lines[3]}" = "markdown:skip:--skip-lint" ]
}

@test "cgw_lint_plan: check mode with CGW_SKIP_LINT=1 umbrella skip" {
  CGW_SKIP_LINT="1" CGW_LINT_CMD="ruff" CGW_FORMAT_CMD="ruff" CGW_TYPECHECK_CMD="mypy" CGW_MARKDOWNLINT_CMD="markdownlint-cli2" \
    run cgw_lint_plan check
  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "lint:skip:CGW_SKIP_LINT=1" ]
  [ "${lines[1]}" = "format:skip:CGW_SKIP_LINT=1" ]
  [ "${lines[2]}" = "typecheck:skip:CGW_SKIP_LINT=1" ]
  [ "${lines[3]}" = "markdown:skip:CGW_SKIP_LINT=1" ]
}

@test "cgw_lint_plan: check mode with --skip-typecheck and --skip-md-lint" {
  CGW_LINT_CMD="ruff" CGW_FORMAT_CMD="ruff" CGW_TYPECHECK_CMD="mypy" CGW_MARKDOWNLINT_CMD="markdownlint-cli2" \
    run cgw_lint_plan check --skip-typecheck --skip-md-lint
  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "lint:run:configured" ]
  [ "${lines[1]}" = "format:run:configured" ]
  [ "${lines[2]}" = "typecheck:skip:--skip-typecheck" ]
  [ "${lines[3]}" = "markdown:skip:--skip-md-lint" ]
}

@test "cgw_lint_plan: check mode with --md-only" {
  CGW_LINT_CMD="ruff" CGW_FORMAT_CMD="ruff" CGW_TYPECHECK_CMD="mypy" CGW_MARKDOWNLINT_CMD="markdownlint-cli2" \
    run cgw_lint_plan check --md-only
  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "lint:skip:--md-only" ]
  [ "${lines[1]}" = "format:skip:--md-only" ]
  [ "${lines[2]}" = "typecheck:skip:--md-only" ]
  [ "${lines[3]}" = "markdown:run:configured" ]
}

@test "cgw_lint_plan: check mode with --modified-only" {
  CGW_LINT_CMD="ruff" CGW_FORMAT_CMD="ruff" CGW_TYPECHECK_CMD="mypy" CGW_MARKDOWNLINT_CMD="markdownlint-cli2" \
    run cgw_lint_plan check --modified-only
  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "lint:run:configured" ]
  [ "${lines[1]}" = "format:run:configured" ]
  [ "${lines[2]}" = "typecheck:skip:--modified-only" ]
  [ "${lines[3]}" = "markdown:skip:--modified-only" ]
}

@test "cgw_lint_plan: fix mode skips typecheck and runs markdown under --modified-only" {
  CGW_LINT_CMD="ruff" CGW_FORMAT_CMD="ruff" CGW_TYPECHECK_CMD="mypy" CGW_MARKDOWNLINT_CMD="markdownlint-cli2" \
    run cgw_lint_plan fix --modified-only
  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "lint:run:configured" ]
  [ "${lines[1]}" = "format:run:configured" ]
  [ "${lines[2]}" = "typecheck:skip:no fix support" ]
  [ "${lines[3]}" = "markdown:run:configured" ]
}

@test "cgw_lint_plan: rejects invalid mode or mutually exclusive flags" {
  run cgw_lint_plan invalid_mode
  [ "${status}" -ne 0 ]

  run cgw_lint_plan check --skip-md-lint --md-only
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"mutually exclusive"* ]]

  run cgw_lint_plan check --modified-only --md-only
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"not supported together"* ]]
}

# ── cgw_run_*() result-var and mode ──────────────────────────────────────────

@test "cgw_run_lint_check: returns Lint:PASSED:0 in result-var on clean run" {
  local mock_bin="${BATS_TEST_TMPDIR}/mock_ruff_pass"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${mock_bin}"
  chmod +x "${mock_bin}"

  local my_result=""
  CGW_LINT_CMD="${mock_bin}" cgw_run_lint_check --mode plain --result-var my_result
  [ "${my_result}" = "Lint:PASSED:0" ]
}

@test "cgw_run_lint_check: plain mode suppresses section headers/footers" {
  local mock_bin="${BATS_TEST_TMPDIR}/mock_ruff_plain"
  printf '#!/usr/bin/env bash\necho "plain output test"\nexit 0\n' > "${mock_bin}"
  chmod +x "${mock_bin}"

  CGW_LINT_CMD="${mock_bin}" run cgw_run_lint_check --mode plain
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"plain output test"* ]]
  [[ "${output}" != *"========================================"* ]]
  [[ "${output}" != *"[LINT CHECK] Started"* ]]
}

@test "cgw_run_typecheck: honors CGW_SKIP_LINT=1 umbrella skip" {
  local my_res=""
  CGW_SKIP_LINT=1 CGW_TYPECHECK_CMD="fake-tc" cgw_run_typecheck --mode plain --result-var my_res
  [ "${my_res}" = "Typecheck:SKIPPED:0" ]
}

@test "cgw_run_format_check: reports Format:WARN on failure when non-blocking" {
  local mock_bin="${BATS_TEST_TMPDIR}/mock_format_fail"
  printf '#!/usr/bin/env bash\necho "format error"\nexit 1\n' > "${mock_bin}"
  chmod +x "${mock_bin}"

  local fmt_res=""
  CGW_FORMAT_CHECK_NONBLOCKING=1 CGW_FORMAT_CMD="${mock_bin}" \
    cgw_run_format_check --mode plain --result-var fmt_res || true
  [ "${fmt_res}" = "Format:WARN:0" ]
}

# ── cgw_pushed_files_for_lint() / cgw_snapshot_tree() ─────────────────────────
# These build their own scratch repo: the shared repo above must not be mutated
# in ways later tests could observe.

_pushed_scratch_repo() {
  PROJECT_ROOT="${BATS_TEST_TMPDIR}/scratch"
  export PROJECT_ROOT
  git init -q "${PROJECT_ROOT}"
  git -C "${PROJECT_ROOT}" config user.email t@t
  git -C "${PROJECT_ROOT}" config user.name t
  echo base >"${PROJECT_ROOT}/base.py"
  git -C "${PROJECT_ROOT}" add base.py
  git -C "${PROJECT_ROOT}" commit -q -m "chore: base"
  git -C "${PROJECT_ROOT}" tag base-ref
}

_scratch_commit() {
  echo "$2" >"${PROJECT_ROOT}/$1"
  git -C "${PROJECT_ROOT}" add "$1"
  git -C "${PROJECT_ROOT}" commit -q -m "chore: $1"
}

@test "cgw_pushed_files_for_lint: with a base lists changed files filtered by extension" {
  _pushed_scratch_repo
  _scratch_commit a.py 1
  _scratch_commit notes.txt 1
  run cgw_pushed_files_for_lint HEAD base-ref "*.py"
  [ "${status}" -eq 0 ]
  [ "${output}" = "a.py" ]
}

@test "cgw_pushed_files_for_lint: a file added then deleted inside the range is excluded" {
  _pushed_scratch_repo
  _scratch_commit gone.py 1
  _scratch_commit kept.py 1
  git -C "${PROJECT_ROOT}" rm -q gone.py
  git -C "${PROJECT_ROOT}" commit -q -m "chore: drop gone"
  run cgw_pushed_files_for_lint HEAD base-ref "*.py"
  [ "${output}" = "kept.py" ]
}

@test "cgw_pushed_files_for_lint: without a base uses commits no remote ref contains" {
  _pushed_scratch_repo
  git -C "${PROJECT_ROOT}" update-ref refs/remotes/origin/main HEAD
  _scratch_commit fresh.py 1
  run cgw_pushed_files_for_lint HEAD "" "*.py"
  [ "${output}" = "fresh.py" ]
}

@test "cgw_pushed_files_for_lint: without a base includes files changed in unpushed merge commits" {
  _pushed_scratch_repo
  git -C "${PROJECT_ROOT}" update-ref refs/remotes/origin/main HEAD
  git -C "${PROJECT_ROOT}" checkout -q -b feat
  _scratch_commit branch.py "feat content"
  git -C "${PROJECT_ROOT}" checkout -q -b other-branch refs/remotes/origin/main
  _scratch_commit other.py "other content"
  git -C "${PROJECT_ROOT}" merge -q --no-ff feat -m "merge: feat into other-branch"
  run cgw_pushed_files_for_lint HEAD "" "*.py"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"branch.py"* ]]
  [[ "${output}" == *"other.py"* ]]
}

@test "cgw_snapshot_tree: materialises the committed tree and leaves index and worktree alone" {
  _pushed_scratch_repo
  _scratch_commit committed.py "ok"
  echo "dirty" >"${PROJECT_ROOT}/committed.py"
  echo "x" >"${PROJECT_ROOT}/untracked.py"
  local before dest="${BATS_TEST_TMPDIR}/snap"
  before="$(git -C "${PROJECT_ROOT}" status --porcelain)"
  mkdir "${dest}"
  run cgw_snapshot_tree HEAD "${dest}"
  [ "${status}" -eq 0 ]
  [ "$(cat "${dest}/committed.py")" = "ok" ]
  [ ! -e "${dest}/untracked.py" ]
  [ "$(git -C "${PROJECT_ROOT}" status --porcelain)" = "${before}" ]
}

@test "cgw_snapshot_tree: rejects a missing destination" {
  _pushed_scratch_repo
  run cgw_snapshot_tree HEAD "${BATS_TEST_TMPDIR}/nope"
  [ "${status}" -eq 1 ]
}

# ── cgw_rm_tmpdir() ───────────────────────────────────────────────────────────

@test "cgw_rm_tmpdir: removes a cgw- prefixed directory" {
  local d="${BATS_TEST_TMPDIR}/cgw-snap.abc123"
  mkdir -p "${d}/sub" && echo x >"${d}/sub/f"
  run cgw_rm_tmpdir "${d}"
  [ "${status}" -eq 0 ]
  [ ! -e "${d}" ]
}

@test "cgw_rm_tmpdir: refuses a directory without the cgw- prefix" {
  local d="${BATS_TEST_TMPDIR}/keepme"
  mkdir -p "${d}" && echo x >"${d}/f"
  run cgw_rm_tmpdir "${d}"
  [ "${status}" -eq 0 ]
  [ -f "${d}/f" ]
}

@test "cgw_rm_tmpdir: is a no-op for an empty argument or a file" {
  run cgw_rm_tmpdir ""
  [ "${status}" -eq 0 ]
  echo x >"${BATS_TEST_TMPDIR}/cgw-file"
  run cgw_rm_tmpdir "${BATS_TEST_TMPDIR}/cgw-file"
  [ "${status}" -eq 0 ]
  [ -f "${BATS_TEST_TMPDIR}/cgw-file" ]
}

# ── Reflog action provenance ──────────────────────────────────────────────────

# ── cgw_backup_file pruning ───────────────────────────────────────────────────

@test "cgw_backup_file: keeps the original .bak and only the newest 3 timestamped backups" {
  local f="${BATS_TEST_TMPDIR}/hook"
  local i
  for i in 1 2 3 4 5 6; do
    echo "v${i}" >"${f}"
    cgw_backup_file "${f}" >/dev/null
    sleep 1 # timestamps have one-second resolution
  done
  [ "$(cat "${f}.bak")" = "v1" ]
  [ "$(ls -1 "${f}".bak.* | wc -l | tr -d ' ')" -eq 3 ]
  # The survivors are the newest three (v4..v6); v2 and v3 were pruned.
  local kept
  kept="$(cat "${f}".bak.* | sort | tr '\n' ' ')"
  [ "${kept}" = "v4 v5 v6 " ]
}

@test "cgw_set_reflog_action: sets GIT_REFLOG_ACTION with default prefix" {
  cgw_set_reflog_action "test_op"
  [ "${GIT_REFLOG_ACTION}" = "cgw: test_op" ]
}

@test "cgw_set_reflog_action: respects custom CGW_REFLOG_PREFIX" {
  local CGW_REFLOG_PREFIX="custom"
  cgw_set_reflog_action "custom_op"
  [ "${GIT_REFLOG_ACTION}" = "custom: custom_op" ]
}

@test "cgw_set_reflog_action: stamps git reflog on commit" {
  _pushed_scratch_repo
  cgw_set_reflog_action "commit_provenance_test"
  echo "content" >"${PROJECT_ROOT}/prov.txt"
  git -C "${PROJECT_ROOT}" add prov.txt
  git -C "${PROJECT_ROOT}" commit -m "chore: test provenance"
  local last_action
  last_action="$(git -C "${PROJECT_ROOT}" reflog -1 --format="%gs")"
  [[ "${last_action}" == *"cgw: commit_provenance_test"* ]]
}

# ── cgw_run_local_hook ─────────────────────────────────────────────────────────

# Write an executable .githooks/<name>.local under <root> that records its args and stdin.
_make_local_hook() {
  local root="$1" name="$2" rc="${3:-0}"
  mkdir -p "${root}/.githooks"
  printf '#!/usr/bin/env bash\necho "args=$*" >"%s/hook_ran.txt"\ncat >>"%s/hook_ran.txt"\nexit %s\n' \
    "${root}" "${root}" "${rc}" >"${root}/.githooks/${name}.local"
  chmod +x "${root}/.githooks/${name}.local"
}

@test "cgw_run_local_hook: returns 0 and prints nothing when no extension exists" {
  _pushed_scratch_repo
  cd "${PROJECT_ROOT}"
  run cgw_run_local_hook "${PROJECT_ROOT}" pre-commit
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "cgw_run_local_hook: runs the extension with its arguments and stdin" {
  _pushed_scratch_repo
  _make_local_hook "${PROJECT_ROOT}" pre-push
  cd "${PROJECT_ROOT}"
  run bash -c "source '${CGW_PROJECT_ROOT}/scripts/git/_common.sh'; printf 'refs/heads/x abc\n' | cgw_run_local_hook '${PROJECT_ROOT}' pre-push origin url"
  [ "$status" -eq 0 ]
  grep -qx 'args=origin url' "${PROJECT_ROOT}/hook_ran.txt"
  grep -qx 'refs/heads/x abc' "${PROJECT_ROOT}/hook_ran.txt"
}

@test "cgw_run_local_hook: returns 1 with the error banner when the extension fails" {
  _pushed_scratch_repo
  _make_local_hook "${PROJECT_ROOT}" pre-commit 1
  cd "${PROJECT_ROOT}"
  run cgw_run_local_hook "${PROJECT_ROOT}" pre-commit </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR [pre-commit]: .githooks/pre-commit.local failed."* ]]
}

@test "cgw_run_local_hook: falls back to the main worktree's extension from a linked worktree" {
  _pushed_scratch_repo
  _make_local_hook "${PROJECT_ROOT}" pre-commit
  git -C "${PROJECT_ROOT}" worktree add --quiet -b feature/wt "${BATS_TEST_TMPDIR}/wt"
  [ ! -e "${BATS_TEST_TMPDIR}/wt/.githooks" ]
  cd "${BATS_TEST_TMPDIR}/wt"
  run cgw_run_local_hook "${BATS_TEST_TMPDIR}/wt" pre-commit </dev/null
  [ "$status" -eq 0 ]
  # The extension ran from the main worktree: its marker is written there.
  [ -f "${PROJECT_ROOT}/hook_ran.txt" ]
}

@test "cgw_run_local_hook: returns 0 when the main worktree path cannot be resolved" {
  # Outside any repository `git worktree list` prints nothing. The guard keeps the fallback from
  # building /.githooks/pre-commit.local; a root-level hook can't be planted portably to prove
  # that, so this pins only the no-error, no-output result.
  mkdir -p "${BATS_TEST_TMPDIR}/norepo"
  cd "${BATS_TEST_TMPDIR}/norepo"
  run cgw_run_local_hook "${BATS_TEST_TMPDIR}/norepo" pre-commit </dev/null
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

