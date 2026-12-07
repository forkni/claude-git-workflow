#!/usr/bin/env bats
# Every entry script in scripts/git/ and every git hook that calls a library function lists
# it in _NEEDS and refuses to run when one is missing. A half-applied tooling update pairs a
# new script with older libraries; a missing function exits 127, which a check reads as "no".
#
# Limits: a definition counts only in scripts/git/_*.sh, and a call only by its literal name
# (not through a variable). The guard covers cgw_* names; the unprefixed helpers below
# predate it and have shipped since v0.3.2, so every supported library has them. The
# frozen list makes any new library function take the cgw_ prefix, and so the guard.

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  LIB_FNS="${BATS_TEST_TMPDIR}/lib_fns"
  _fn_names '_?cgw_[a-z0-9_]+' "${ROOT}"/scripts/git/_*.sh | sort -u >"${LIB_FNS}"
}

# _fn_names <name-ERE> <file>...: the functions the files declare, as name() or function name.
# `function name(args)` with parameters is awk inside a script (_lib_remote.sh), not bash.
_fn_names() {
  local re="$1"
  shift
  sed -nE -e "s/^[[:space:]]*(${re})[[:space:]]*\(\).*/\1/p" \
    -e "s/^[[:space:]]*function[[:space:]]+(${re})[[:space:]]*(\(\)|\{|$).*/\1/p" "$@"
}

# _needs_block <file> print|del: the _NEEDS=( ... ) lines, or the file without them
_needs_block() {
  awk -v mode="$2" '/^_NEEDS=\(/ { f = 1 } (mode == "print") == (f == 1) { print } f && /\)/ { f = 0 }' "$1"
}

# _defined <file>: the cgw_ functions <file> defines itself
_defined() { _fn_names '_?cgw_[a-z0-9_]+' "$1" | sort -u; }

# _wanted <file>: the library functions <file> calls, less its own and the optional ones
_wanted() {
  local own="${BATS_TEST_TMPDIR}/own" optional="${BATS_TEST_TMPDIR}/optional"
  _defined "$1" >"${own}"
  sed -nE 's/^# _NEEDS optional: ([a-z0-9_ ]+).*/\1/p' "$1" | tr ' ' '\n' | grep . >"${optional}" || true
  _needs_block "$1" del | grep -v '^[[:space:]]*#' |
    grep -oE '(^|[^A-Za-z0-9_])_?cgw_[a-z0-9_]+' | grep -oE '_?cgw_.*' | sort -u |
    grep -xFf "${LIB_FNS}" | grep -vxFf "${own}" | grep -vxFf "${optional}" || true
}

# _listed <file>: the functions in its _NEEDS list
_listed() { _needs_block "$1" print | { grep -oE '_?cgw_[a-z0-9_]+' || true; } | sort -u; }

@test "a new library function takes the cgw_ prefix: the unprefixed ones are frozen" {
  local frozen="_detect_project_root ensure_no_stale_index_lock err err_tee get_lint_exclusions
get_python_path get_timestamp init_logging log_message log_section_end log_section_start
log_summary_table run_git_with_logging run_tool_with_logging validate_branch_pair" have
  have=$(_fn_names '[A-Za-z_][A-Za-z0-9_]*' "${ROOT}"/scripts/git/_*.sh | grep -vE '^_?cgw_' | LC_ALL=C sort -u | tr '\n' ' ')
  [ "${have}" == "$(tr ' ' '\n' <<<"${frozen//$'\n'/ }" | LC_ALL=C sort -u | tr '\n' ' ')" ] || {
    echo "library functions without the cgw_ prefix: ${have}"
    echo "name a new one cgw_<name>, so _NEEDS covers it"
    false
  }
}

@test "the library function list is not empty" {
  [ "$(wc -l <"${LIB_FNS}")" -gt 20 ]
}

@test "every entry script and hook lists in _NEEDS exactly the library functions it calls" {
  local f name want have bad=""
  for f in "${ROOT}"/scripts/git/[!_]*.sh "${ROOT}"/hooks/pre-*; do
    name="${f#"${ROOT}"/}"
    # The repair path: it must run against older libraries to replace them.
    [[ "${name}" == scripts/git/sync_cgw_tooling.sh ]] && continue
    want=$(_wanted "${f}")
    have=$(_listed "${f}")
    [[ "${want}" == "${have}" ]] && continue
    bad+=$'\n'"${name}: calls [$(tr '\n' ' ' <<<"${want}")] lists [$(tr '\n' ' ' <<<"${have}")]"
  done
  [ -z "${bad}" ] || {
    echo "_NEEDS out of date:${bad}"
    false
  }
}

@test "every _NEEDS loop refuses: it exits or reports a failure" {
  local f bad=""
  for f in $(grep -l '^_NEEDS=(' "${ROOT}"/scripts/git/*.sh "${ROOT}"/hooks/*); do
    sed -n '/^for _fn in "\${_NEEDS\[@\]}"; do/,/^done/p' "${f}" | grep -qE 'exit [12]|_fail_report' ||
      bad+=" ${f#"${ROOT}"/}"
  done
  [ -z "${bad}" ] || {
    echo "no refusal in:${bad}"
    false
  }
}

@test "a script refuses when a library function it lists is missing" {
  local lib="${BATS_TEST_TMPDIR}/oldlib"
  mkdir -p "${lib}"
  cp -R "${ROOT}"/scripts/git/. "${lib}/"
  printf '\nunset -f cgw_default_branch\n' >>"${lib}/_common.sh"
  run bash -c "cd '${ROOT}' && CGW_NON_INTERACTIVE=1 bash '${lib}/branch_diff.sh' 2>&1"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"do not match branch_diff.sh: no cgw_default_branch"* ]]
}

@test "repo_state.sh reports a missing library function as error=tooling-mismatch" {
  local lib="${BATS_TEST_TMPDIR}/oldlib"
  mkdir -p "${lib}"
  cp -R "${ROOT}"/scripts/git/. "${lib}/"
  printf '\nunset -f cgw_is_local_file\n' >>"${lib}/_common.sh"
  run --separate-stderr bash -c "cd '${ROOT}' && bash '${lib}/repo_state.sh'"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"error=tooling-mismatch"* ]]
  [[ "${stderr}" == *"do not match repo_state.sh: no cgw_is_local_file"* ]]
}
