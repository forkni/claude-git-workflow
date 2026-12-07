#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# check_lint.sh - Lint validation (read-only, no modifications)
# Purpose: Check code quality without making changes
# Usage: ./scripts/git/check_lint.sh [OPTIONS]
#
# Globals:
#   SCRIPT_DIR     - Directory containing this script
#   PROJECT_ROOT   - Auto-detected git repo root (set by _config.sh)
#   logfile        - Set by init_logging
#   CGW_LINT_CMD   - Lint tool to use (default: ruff; empty = skip)
# Returns:
#   0 on all checks pass
#   1 on lint/markdown errors (interactive callers may still offer an override)
#   2 on typecheck errors specifically (fatal -- push_validated.sh never offers
#     an interactive override for this code, only --skip-typecheck/CGW_SKIP_TYPECHECK=1)
#   3 on --ref snapshot setup failure (unresolvable ref, extraction error): the
#     checks never ran, so this is fatal and never overridable as a "lint failure"
#
# Snapshot mode (--ref <rev>): check the COMMITTED tree of <rev>, extracted into a
# throwaway directory, instead of the working tree -- uncommitted and untracked
# changes cannot affect the result. Typecheck always covers the whole snapshot
# (a type checker needs whole-program context); lint/format/markdown narrow to
# the files a push would publish when --base <rev> or --unpushed is also given.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_lint_plan cgw_modified_files_for_lint cgw_pushed_files_for_lint
  cgw_resolve_lint_binary cgw_run_format_check cgw_run_lint_check cgw_run_markdownlint_check
  cgw_run_typecheck cgw_snapshot_tree)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match check_lint.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done

# Remove the --ref snapshot directory (and the import-isolation shim dir). Only
# ever deletes the exact directories mktemp created (cgw-snap.* names), never
# an arbitrary path.
# shellcheck disable=SC2329 # invoked via trap
_cgw_snapshot_cleanup() {
  local d
  # Windows cannot delete a directory that is the process cwd.
  cd "${PROJECT_ROOT:-/}" 2>/dev/null || cd / || true
  for d in "${CGW_SNAPSHOT_DIR:-}" "${CGW_SNAPSHOT_AUX_DIR:-}"; do
    [[ -n "${d}" && "${d##*/}" == cgw-snap.* && -d "${d}" ]] && rm -rf "${d}"
  done
  return 0
}

# Keep the snapshot typecheck from importing the working tree through the real
# venv. An editable install leaves a .pth entry (or an __editable__ finder)
# pointing at <project>/src, so a module missing from the snapshot would still
# resolve to its untracked worktree copy and the gate would pass on code CI
# will reject. Python imports a sitecustomize from PYTHONPATH before any tool
# runs; this one chains to the next sitecustomize (e.g. a user-site hook), then
# drops every sys.path entry under the project root except the snapshot and the
# interpreter prefixes (the venv and its base install), and the setuptools editable finders.
# Args: $1 = shim dir (outside the snapshot, so a `.` scan never sees it).
_cgw_isolate_worktree_imports() {
  local shim="$1" sep=":" snap="${CGW_SNAPSHOT_DIR}" root="${PROJECT_ROOT}" shim_n
  cat >"${shim}/sitecustomize.py" <<'PYEOF'
import importlib.abc
import os
import sys


def _chain():
    here = os.path.normcase(os.path.dirname(os.path.abspath(__file__)))
    for entry in list(sys.path):
        cand = os.path.join(entry or os.getcwd(), "sitecustomize.py")
        if os.path.normcase(os.path.dirname(os.path.abspath(cand))) == here:
            continue
        if os.path.isfile(cand):
            with open(cand, "rb") as fh:
                code = compile(fh.read(), cand, "exec")
            exec(code, {"__name__": "sitecustomize", "__file__": cand})
            return


def _under(path, base):
    path = os.path.normcase(os.path.abspath(path))
    return path == base or path.startswith(base + os.sep)


try:
    _chain()
except Exception:
    pass

_root = os.environ.get("CGW_ISOLATE_ROOT")
if _root:
    _root = os.path.normcase(os.path.abspath(_root))
    _keep = [os.path.normcase(os.path.abspath(os.environ.get("CGW_ISOLATE_KEEP", os.getcwd())))]
    for _p in (sys.prefix, sys.exec_prefix, sys.base_prefix, sys.base_exec_prefix):
        _keep.append(os.path.normcase(os.path.abspath(_p)))
    sys.path[:] = [
        p for p in sys.path
        if p == "" or any(_under(p, k) for k in _keep) or not _under(p, _root)
    ]
    sys.meta_path[:] = [
        f for f in sys.meta_path
        if not getattr(type(f), "__module__", "").startswith("__editable__")
    ]
PYEOF
  shim_n="${shim}"
  if command -v cygpath >/dev/null 2>&1; then
    # Native Windows python: ';' separator, drive-letter paths MSYS leaves alone.
    sep=";"
    shim_n="$(cygpath -m "${shim}")"
    snap="$(cygpath -m "${snap}")"
    root="$(cygpath -m "${root}")"
  fi
  export CGW_ISOLATE_ROOT="${root}" CGW_ISOLATE_KEEP="${snap}"
  export PYTHONPATH="${shim_n}${PYTHONPATH:+${sep}${PYTHONPATH}}"
}

# Print the usage text for --help.
_usage() {
  echo "Usage: ./scripts/git/check_lint.sh [OPTIONS]"
  echo ""
  echo "Run lint and format checks (read-only, no modifications)."
  echo ""
  echo "Options:"
  echo "  --modified-only   Only check files modified vs HEAD"
  echo "  --ref <rev>       Check the committed tree of <rev> (in a temp dir), not the"
  echo "                    working tree; uncommitted changes are ignored. Typecheck is"
  echo "                    whole-snapshot; incompatible with --modified-only/--md-only"
  echo "  --base <rev>      With --ref: lint/format/markdown only files changed in"
  echo "                    <rev-base>...<ref> (what a push would publish)"
  echo "  --unpushed        With --ref: scope to files in commits no remote-tracking ref"
  echo "                    has yet (new-branch push); alternative to --base"
  echo "  --no-venv         Use system lint tool instead of .venv"
  echo "  --skip-lint       Skip all lint checks (code, markdown, and typecheck)"
  echo "  --skip-md-lint    Skip markdown lint only (CGW_MARKDOWNLINT_CMD step)"
  echo "  --skip-typecheck  Skip typecheck only (CGW_TYPECHECK_CMD step)"
  echo "  --md-only         Only check markdown (skip code lint + format + typecheck)"
  echo "  -h, --help        Show this help"
  echo ""
  echo "Exit codes: 0 ok, 1 lint/markdown errors, 2 typecheck errors,"
  echo "            3 --ref snapshot could not be prepared (checks did not run)"
  echo ""
  echo "Environment:"
  echo "  CGW_NO_VENV=1          Same as --no-venv"
  echo "  CGW_SKIP_LINT=1        Same as --skip-lint"
  echo "  CGW_SKIP_MD_LINT=1     Same as --skip-md-lint"
  echo "  CGW_SKIP_TYPECHECK=1   Same as --skip-typecheck"
  echo "  CGW_LINT_CMD=<tool>    Override lint tool (default: ruff)"
  echo "  CGW_TYPECHECK_CMD=<tool>  Override typecheck tool (empty = skip)"
  echo "  (Also: CLAUDE_GIT_NO_VENV)"
}

# Resolve the files a push would publish, for scoped --ref checks. Prints one
# `C:<path>` line per code file and one `M:<path>` line per markdown file.
# Returns 3, after reporting, when either file set cannot be resolved.
#   _scoped_files <ref_sha> <base> <ref>
_scoped_files() {
  local ref_sha="$1" base="$2" ref="$3"
  local _resolved_code _resolved_md _lf
  if ! _resolved_code="$(cgw_pushed_files_for_lint "${ref_sha}" "${base}")"; then
    err "Failed to resolve pushed code files for ${ref}"
    return 3
  fi
  # Same scope as the worktree markdown step: CGW_MARKDOWNLINT_PATHS, as git
  # glob pathspecs (plain "**/*.md" would miss root-level files; "!x"/"#x"
  # markdownlint-cli2 negations become excludes).
  # Split via read (not an unquoted expansion) so bash never pathname-expands "**".
  local _md_globs="" _mt
  local -a _md_toks=()
  read -r -a _md_toks <<<"${CGW_MARKDOWNLINT_PATHS:-**/*.md}"
  for _mt in "${_md_toks[@]}"; do
    case "${_mt}" in
      '!'* | '#'*) _md_globs+=" :(glob,exclude)${_mt:1}" ;;
      *) _md_globs+=" :(glob)${_mt}" ;;
    esac
  done
  if ! _resolved_md="$(cgw_pushed_files_for_lint "${ref_sha}" "${base}" "${_md_globs# }")"; then
    err "Failed to resolve pushed markdown files for ${ref}"
    return 3
  fi
  while IFS= read -r _lf; do
    if [[ -n "${_lf}" ]]; then printf 'C:%s\n' "${_lf}"; fi
  done <<<"${_resolved_code}"
  # A directory or "**/*" entry in CGW_MARKDOWNLINT_PATHS matches every changed
  # file under it as a pathspec; only markdown may reach markdownlint.
  while IFS= read -r _lf; do
    case "${_lf}" in
      *.md | *.markdown) printf 'M:%s\n' "${_lf}" ;;
    esac
  done <<<"${_resolved_md}"
  return 0
}

# Extract the committed tree of <ref_sha> into a throwaway directory and enter it.
# Sets the snapshot globals and EXIT/INT/TERM traps; returns 3, after reporting,
# when the snapshot cannot be prepared (checks did not run).
#   _step_snapshot <ref> <ref_sha>
_step_snapshot() {
  local ref="$1" ref_sha="$2"
  CGW_SNAPSHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/cgw-snap.XXXXXX")" || {
    err "Cannot create snapshot directory"
    return 3
  }
  trap _cgw_snapshot_cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if ! cgw_snapshot_tree "${ref_sha}" "${CGW_SNAPSHOT_DIR}"; then
    err "Cannot extract a snapshot of ${ref} (${ref_sha:0:12})"
    return 3
  fi

  # The snapshot has no .venv (untracked); point the tools at the real one.
  # shellcheck disable=SC2034  # read by get_python_path
  CGW_VENV_ROOT="${PROJECT_ROOT}"
  export CGW_VENV_ROOT
  # Put the real venv's bin dir on PATH too, so tools the pipeline invokes by
  # bare name (mypy, pyright, ...) resolve from it while cwd is the snapshot.
  local _vbin=""
  if get_python_path 2>/dev/null; then
    _vbin="${PYTHON_BIN:-}"
  fi
  if [[ -n "${_vbin}" ]]; then
    # A drive-letter path would be split on ':' inside PATH under MSYS.
    command -v cygpath >/dev/null 2>&1 && _vbin="$(cygpath -u "${_vbin}")"
    export VIRTUAL_ENV="${PROJECT_ROOT}/.venv"
    export PATH="${_vbin}:${PATH}"
  fi

  CGW_SNAPSHOT_AUX_DIR="$(mktemp -d "${TMPDIR:-/tmp}/cgw-snap.XXXXXX")" || {
    err "Cannot create snapshot directory"
    return 3
  }
  _cgw_isolate_worktree_imports "${CGW_SNAPSHOT_AUX_DIR}"

  cd "${CGW_SNAPSHOT_DIR}" || {
    err "Cannot enter snapshot directory"
    return 3
  }
}

# --modified-only mode: lint and format the files modified vs HEAD (console only).
# Returns the exit code for the script; typecheck is deliberately not run here.
#   _step_modified_only <lint_act> <format_act>
_step_modified_only() {
  local lint_act="$1" format_act="$2"
  if [[ -z "${CGW_LINT_CMD:-}" ]] && [[ -z "${CGW_FORMAT_CMD:-}" ]]; then
    echo "[OK] No code lint or format tool configured for --modified-only (CGW_LINT_CMD and CGW_FORMAT_CMD not set)"
    return 0
  fi
  local modified_files
  modified_files=$(cgw_modified_files_for_lint)
  if [[ -z "$modified_files" ]]; then
    echo "[OK] No modified files to check"
    return 0
  fi

  echo "=== Modified-Only Lint Check ==="
  echo "Files: $modified_files"
  echo ""

  local -a files=()
  read -r -a files <<<"${modified_files}"
  local EXIT_CODE=0
  if [[ "$lint_act" == "run" ]]; then
    cgw_run_lint_check "${files[@]}" || EXIT_CODE=1
  fi
  # Non-blocking locally: mirrors full-mode (overall_status gates on lint+markdown
  # only). A format diff is reported but never gates the exit code -- only the
  # lint step above does. CI is stricter: its shfmt step is continue-on-error, but
  # the "Aggregate lint verdict" step fails the job on it, so run fix_lint.sh first.
  if [[ "$format_act" == "run" ]]; then
    if ! CGW_FORMAT_CHECK_NONBLOCKING=1 cgw_run_format_check "${files[@]}"; then
      echo "[WARN] Format issues found (non-blocking) -- run fix_lint.sh to auto-format"
    fi
  fi

  return $EXIT_CODE
}

main() {
  local modified_only=0
  local md_only=0
  local ref="" base="" unpushed=0
  # The parse loop below consumes "$@"; cgw_lint_plan needs the originals.
  local -a orig_args=("$@")

  while [[ $# -gt 0 ]]; do
    local arg="$1"
    case "$arg" in
      --help | -h)
        _usage
        exit 0
        ;;
      --no-venv)
        CGW_NO_VENV=1
        SKIP_VENV=1
        ;;
      --modified-only)
        modified_only=1
        ;;
      --md-only)
        md_only=1
        ;;
      --ref | --base)
        if [[ $# -lt 2 || -z "${2:-}" || "${2}" == -* ]]; then
          echo "[ERROR] ${arg} requires a revision argument" >&2
          exit 1
        fi
        [[ "$arg" == "--ref" ]] && ref="$2" || base="$2"
        shift
        ;;
      --unpushed)
        unpushed=1
        ;;
      --skip-lint | --skip-md-lint | --skip-typecheck) ;;
      *)
        echo "[ERROR] Unknown flag: $arg" >&2
        exit 1
        ;;
    esac
    shift
  done

  # Query the lint pipeline plan
  local plan
  if ! plan=$(cgw_lint_plan check "${orig_args[@]+"${orig_args[@]}"}"); then
    exit 1
  fi

  local lint_act="" lint_reason=""
  local format_act=""
  local tc_act="" tc_reason=""
  local md_act="" md_reason=""
  local _step _act _rsn
  while IFS=: read -r _step _act _rsn; do
    case "$_step" in
      lint)
        lint_act="$_act"
        lint_reason="$_rsn"
        ;;
      format)
        format_act="$_act"
        ;;
      typecheck)
        tc_act="$_act"
        tc_reason="$_rsn"
        ;;
      markdown)
        md_act="$_act"
        md_reason="$_rsn"
        ;;
    esac
  done <<<"${plan}"

  if [[ "$lint_act" == "skip" && "$format_act" == "skip" && "$tc_act" == "skip" && "$md_act" == "skip" ]]; then
    if [[ "$lint_reason" == "--skip-lint" || "$lint_reason" == "CGW_SKIP_LINT=1" ]]; then
      echo "[OK] All lint checks skipped (${lint_reason})"
      exit 0
    elif [[ ${md_only} -eq 1 ]] && [[ "$md_reason" == "CGW_MARKDOWNLINT_CMD not set" ]]; then
      echo "[OK] Markdown lint skipped (CGW_MARKDOWNLINT_CMD not set)"
      exit 0
    elif [[ -z "${CGW_LINT_CMD:-}" && -z "${CGW_FORMAT_CMD:-}" && -z "${CGW_MARKDOWNLINT_CMD:-}" && -z "${CGW_TYPECHECK_CMD:-}" ]]; then
      echo "[OK] All lint checks skipped (CGW_LINT_CMD, CGW_FORMAT_CMD, CGW_MARKDOWNLINT_CMD, and CGW_TYPECHECK_CMD not set)"
      exit 0
    fi
  fi

  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  # Snapshot mode (--ref): check the committed tree of <ref> in a throwaway
  # directory so uncommitted/untracked work cannot affect the verdict.
  local ref_sha="" scoped=0
  local -a lint_files=() md_files=()
  if [[ -n "${ref}" ]]; then
    if ! ref_sha=$(git rev-parse --verify --quiet "${ref}^{commit}"); then
      err "Cannot resolve --ref '${ref}' to a commit"
      exit 3
    fi
    if [[ -n "${base}" ]] && ! git rev-parse --verify --quiet "${base}^{commit}" >/dev/null; then
      err "Cannot resolve --base '${base}' to a commit"
      exit 3
    fi
    if [[ -n "${base}" || ${unpushed} -eq 1 ]]; then
      scoped=1
      local _scoped _sl
      _scoped="$(_scoped_files "${ref_sha}" "${base}" "${ref}")" || exit 3
      while IFS= read -r _sl; do
        case "${_sl}" in
          C:*) lint_files+=("${_sl#C:}") ;;
          M:*) md_files+=("${_sl#M:}") ;;
        esac
      done <<<"${_scoped}"
    fi

    _step_snapshot "${ref}" "${ref_sha}" || exit $?
  fi

  # Handle --modified-only mode (lint pipeline scoped to the modified files; console only)
  # Typecheck is deliberately NOT run here: a typechecker needs whole-program
  # context to resolve types across files, so scoping it to a diff's file
  # list (the way lint/format are scoped below) would misreport errors that
  # originate outside the modified set. Use the full mode for typecheck.
  if [[ "${modified_only}" -eq 1 ]]; then
    _step_modified_only "${lint_act}" "${format_act}"
    exit $?
  fi

  # Full lint check with logging
  init_logging "check_lint"

  local script_start
  script_start=$(date +%s)

  {
    echo "========================================="
    echo "Lint Validation Log"
    echo "========================================="
    echo "Start Time: $(date)"
    echo "Working Directory: ${PROJECT_ROOT}"
    echo "Lint tool: ${CGW_LINT_CMD}"
    if [[ -n "${ref_sha}" ]]; then
      echo "Checked: ${ref_sha} (committed snapshot of ${ref}; uncommitted changes excluded)"
      if [[ ${scoped} -eq 1 ]]; then
        echo "Scope: ${#lint_files[@]} code file(s), ${#md_files[@]} markdown file(s) from the push; typecheck is whole-snapshot"
      fi
    fi
  } >"$logfile"

  local -a results=()
  local lint_status=0 md_lint_status=0 typecheck_status=0

  if [[ ${md_only} -eq 0 ]]; then
    # LINT CHECK
    if [[ "$lint_act" == "run" ]] && [[ ${scoped} -eq 1 && ${#lint_files[@]} -eq 0 ]]; then
      echo "  (lint check skipped -- no pushed files match ${CGW_LINT_EXTENSIONS:-*.py})" | tee -a "$logfile"
    elif [[ "$lint_act" == "run" ]]; then
      local lint_start lint_end lint_duration lint_res
      lint_start=$(date +%s)
      cgw_run_lint_check --result-var lint_res "${lint_files[@]+"${lint_files[@]}"}" || lint_status=1
      lint_end=$(date +%s)
      lint_duration=$((lint_end - lint_start))
      IFS=':' read -r _l_name _l_status _l_errors <<<"${lint_res}"
      results+=("${_l_name}:${_l_status}:${_l_errors}:${lint_duration}")
    fi

    # FORMAT CHECK
    # Non-blocking locally. A format diff is reported but never gates
    # overall_status or the exit code -- only lint and markdown-lint do. CI is
    # stricter: the shfmt step in .github/workflows/branch-protection.yml is
    # continue-on-error, but its "Aggregate lint verdict" step fails the job on it.
    if [[ "$format_act" == "run" ]] && [[ ${scoped} -eq 1 && ${#lint_files[@]} -eq 0 ]]; then
      echo "  (format check skipped -- no pushed files match ${CGW_LINT_EXTENSIONS:-*.py})" | tee -a "$logfile"
    elif [[ "$format_act" == "run" ]]; then
      local format_start format_end format_duration format_res
      format_start=$(date +%s)
      CGW_FORMAT_CHECK_NONBLOCKING=1 cgw_run_format_check --result-var format_res "${lint_files[@]+"${lint_files[@]}"}" || true
      format_end=$(date +%s)
      format_duration=$((format_end - format_start))
      IFS=':' read -r _f_name _f_status _f_errors <<<"${format_res}"
      results+=("${_f_name}:${_f_status}:${_f_errors}:${format_duration}")
    fi

    # TYPECHECK
    # Blocking (joins overall_status below), unlike Format. Whole-project --
    # never scoped to a file list, see the --modified-only comment above.
    if [[ "$tc_act" == "skip" ]]; then
      if [[ "$tc_reason" == "--skip-typecheck" || "$tc_reason" == "CGW_SKIP_TYPECHECK=1" ]]; then
        echo "  (typecheck skipped -- ${tc_reason})" | tee -a "$logfile"
      fi
    elif [[ -n "${CGW_TYPECHECK_CMD}" ]] && {
      get_python_path 2>/dev/null || true
      ! command -v "$(cgw_resolve_lint_binary "${CGW_TYPECHECK_CMD}")" >/dev/null 2>&1
    }; then
      # A configured-but-absent checker would exit 127 with no diagnostics,
      # which reads as "FAILED, 0 errors" and would now BLOCK a push. That is
      # an environment gap, not a type error -- warn and skip instead, the
      # same way an unset CGW_MARKDOWNLINT_CMD is treated as opt-out rather
      # than failure -- UNLESS CGW_TYPECHECK_REQUIRED=1 opts into strict mode,
      # where a missing checker is a hard failure instead of a silent skip.
      if [[ "${CGW_TYPECHECK_REQUIRED:-0}" == "1" ]]; then
        echo "[!] Typecheck FAILED -- '${CGW_TYPECHECK_CMD}' is configured but not found on PATH or in .venv (CGW_TYPECHECK_REQUIRED=1: environment gaps are blocking)" | tee -a "$logfile"
        typecheck_status=1
        results+=("Typecheck:FAILED:0:0")
      else
        echo "[!] Typecheck skipped -- '${CGW_TYPECHECK_CMD}' is configured but not found on PATH or in .venv" | tee -a "$logfile"
      fi
    elif [[ -n "${CGW_TYPECHECK_CMD}" && -f "${PROJECT_ROOT}/uv.lock" ]] && command -v uv >/dev/null 2>&1 &&
      ! { local -a _uv_args=() && read -ra _uv_args <<<"${CGW_UV_SYNC_ARGS:---group dev}" &&
        (cd "${PROJECT_ROOT}" && uv sync --check "${_uv_args[@]}") >>"$logfile" 2>&1; }; then
      # A stale .venv otherwise surfaces as a confusing import error from the
      # typechecker. Name the real cause and the remedy, and skip the typecheck
      # (it would only add noise); still a typecheck-class failure -> exit 2.
      echo "[FAIL] .venv is out of date with uv.lock; remedy: uv sync ${CGW_UV_SYNC_ARGS:---group dev}" | tee -a "$logfile"
      typecheck_status=1
    else
      local tc_start tc_end tc_duration tc_res
      tc_start=$(date +%s)
      cgw_run_typecheck --result-var tc_res || typecheck_status=1
      tc_end=$(date +%s)
      tc_duration=$((tc_end - tc_start))
      IFS=':' read -r _tc_name _tc_status _tc_errors <<<"${tc_res}"
      results+=("${_tc_name}:${_tc_status}:${_tc_errors}:${tc_duration}")
    fi
  else
    echo "  (code lint + format + typecheck skipped -- --md-only)" | tee -a "$logfile"
  fi

  # MARKDOWN LINT
  if [[ "$md_act" == "skip" ]]; then
    if [[ "$md_reason" == "--skip-md-lint" ]]; then
      echo "  (markdown lint skipped -- --skip-md-lint)" | tee -a "$logfile"
    fi
  elif [[ ${scoped} -eq 1 && ${#md_files[@]} -eq 0 ]]; then
    echo "  (markdown lint skipped -- no pushed .md files)" | tee -a "$logfile"
  else
    local md_start md_end md_duration md_res
    md_start=$(date +%s)
    cgw_run_markdownlint_check --result-var md_res "${md_files[@]+"${md_files[@]}"}" || md_lint_status=1
    md_end=$(date +%s)
    md_duration=$((md_end - md_start))
    IFS=':' read -r _md_name _md_status _md_errors <<<"${md_res}"
    results+=("${_md_name}:${_md_status}:${_md_errors}:${md_duration}")
  fi

  log_summary_table "$logfile" "${results[@]+"${results[@]}"}"

  # A FAILED row with 0 parsed errors means the tool exited non-zero without
  # emitting any file:line diagnostics -- a tool/config failure (missing
  # binary, bad flags, crash), not counted lint errors. Name that explicitly
  # instead of leaving "FAILED ... 0 errors" to self-contradict.
  local _row _row_name _row_status _row_errors _row_rest
  for _row in "${results[@]+"${results[@]}"}"; do
    IFS=':' read -r _row_name _row_status _row_errors _row_rest <<<"${_row}"
    if [[ "${_row_status}" == "FAILED" ]] && [[ "${_row_errors}" == "0" ]]; then
      echo "[!] ${_row_name}: tool exited non-zero but no diagnostics were parsed -- likely a tool/config failure, not code errors (see log)" | tee -a "$logfile"
    fi
  done

  local script_end total_duration overall_status
  script_end=$(date +%s)
  total_duration=$((script_end - script_start))

  if [[ $lint_status -eq 0 ]] && [[ $md_lint_status -eq 0 ]] && [[ $typecheck_status -eq 0 ]]; then
    overall_status="PASSED"
  else
    overall_status="FAILED"
  fi

  {
    echo ""
    echo "End Time: $(date)"
    echo "Total Duration: ${total_duration}s"
    echo "STATUS: $overall_status"
  } | tee -a "$logfile"

  echo ""
  echo "Full log: $logfile"

  # Exit 2 (distinct from the generic exit 1) specifically marks a typecheck
  # failure -- callers (push_validated.sh) use this to refuse the interactive
  # "push anyway?" override for type errors while still offering it for
  # lint/markdown failures, matching the blocking-vs-advisory design intent.
  [[ "$overall_status" == "PASSED" ]] && exit 0
  [[ $typecheck_status -ne 0 ]] && exit 2
  exit 1
}

main "$@"
