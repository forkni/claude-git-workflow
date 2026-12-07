#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# cherry_pick_commits.sh - Cherry-pick specific commits from source to target branch
# Purpose: Cherry-pick commits with validation and automatic backup
# Usage: ./scripts/git/cherry_pick_commits.sh [OPTIONS]
#
# Globals:
#   SCRIPT_DIR            - Directory containing this script
#   PROJECT_ROOT          - Auto-detected git repo root (set by _config.sh)
#   logfile               - Set by init_logging
#   CGW_SOURCE_BRANCH     - Source branch (commits come from here; default: development)
#   CGW_TARGET_BRANCH     - Target branch (commits go here; default: main)
#   CGW_DEV_ONLY_FILES    - Space-separated dev-only file patterns (warns if commit touches these)
# Arguments:
#   --non-interactive    Skip prompts; requires --commit
#   --commit <hash>      Commit hash to cherry-pick (skips interactive selection)
#   --only <pathspec>    Partial pick: keep only files matching pathspec (repeatable).
#                        Applies with --no-commit, drops unselected paths, commits
#                        the rest with the original message + a partial-pick note.
#                        Conflicts abort cleanly (no hand-over in partial mode).
#   --no-x               Do not record the source commit. By default the pick gets a
#                        "(cherry picked from commit <sha>)" trailer (git cherry-pick -x),
#                        so the origin stays traceable once the branches diverge.
#   --dry-run            Show commit details without cherry-picking
#   --source <branch>    Override source branch for this invocation
#   --target <branch>    Override target branch for this invocation
#   -h, --help           Show help
# Returns:
#   0 on success, 1 on failure or conflict

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_confirm cgw_create_backup_tag cgw_guard_incoming_local_files
  cgw_resolve_safe_conflicts cgw_run_pre_op_validation cgw_set_non_interactive
  cgw_set_reflog_action cgw_stopped_on_conflicts)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match cherry_pick_commits.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done
cgw_set_reflog_action "cherry_pick_commits"

init_logging "cherry_pick_commits"
ensure_no_stale_index_lock || exit 1

_cp_original_branch=""
_cp_did_checkout_target=0

_cleanup_cherry_pick() {
  local current
  current=$(git branch --show-current 2>/dev/null || true)
  if [[ ${_cp_did_checkout_target} -eq 1 ]] && [[ -n "${_cp_original_branch}" ]] &&
    [[ "${current}" != "${_cp_original_branch}" ]]; then
    echo "" >&2
    echo "[!] Interrupted -- you are on branch: ${current}" >&2
    echo "  Returning to: ${_cp_original_branch}" >&2
    if git rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null 2>&1; then
      git cherry-pick --abort 2>/dev/null || true
    fi
    git checkout "${_cp_original_branch}" 2>/dev/null || true
  fi
}
trap _cleanup_cherry_pick EXIT INT TERM

# _cp_return_to_original <branch> - leave the target branch on an error path; if that
# fails, say so (the EXIT trap retries quietly, but the user must know where they are).
_cp_return_to_original() {
  git checkout "$1" ||
    err_tee "[!] Could not return to $1 -- you are still on $(git branch --show-current)"
}

# Print the usage text for --help.
_usage() {
  echo "Usage: ./scripts/git/cherry_pick_commits.sh [OPTIONS]"
  echo ""
  echo "Cherry-pick a commit from source branch to target branch with validation."
  echo ""
  echo "Options:"
  echo "  --non-interactive    Skip prompts; requires --commit"
  echo "  --commit <hash>      Commit hash to cherry-pick (skips interactive selection)"
  echo "  --only <pathspec>    Cherry-pick only files matching pathspec (repeatable)."
  echo "                       Unselected paths are dropped; the commit keeps the"
  echo "                       original message plus a partial-pick note. On conflict"
  echo "                       the partial pick aborts (nothing applied)."
  echo "  --no-x               Do not append the '(cherry picked from commit <sha>)' trailer"
  echo "                       (default: recorded, as with git cherry-pick -x)"
  echo "  --dry-run            Show commit details without cherry-picking"
  echo "  --source <branch>    Override source branch for this invocation"
  echo "  --target <branch>    Override target branch for this invocation"
  echo "  -h, --help           Show this help"
  echo ""
  echo "Configuration:"
  echo "  CGW_SOURCE_BRANCH     Branch commits come from (default: development)"
  echo "  CGW_TARGET_BRANCH     Branch commits go to (default: main)"
  echo "  CGW_DEV_ONLY_FILES    Dev-only paths to warn about (default: empty)"
  echo ""
  echo "Environment:"
  echo "  CGW_NON_INTERACTIVE=1   Same as --non-interactive"
  echo "  CGW_NON_INTERACTIVE=0   Read answers from stdin (piped answers are ignored otherwise)"
}

# [2/6] Record the current branch in _cp_original_branch and check out the target.
# Returns 1, after reporting, when either step fails.
#   _step_checkout_target <tgt_branch>
_step_checkout_target() {
  local tgt_branch="$1"
  log_section_start "GIT CHECKOUT TARGET" "$logfile"

  local original_branch
  original_branch=$(git branch --show-current)
  _cp_original_branch="${original_branch}"

  if [[ -z "${original_branch}" ]]; then
    err_tee "[FAIL] Failed to determine current branch"
    log_section_end "GIT CHECKOUT TARGET" "$logfile" "1"
    return 1
  fi

  echo "Current branch: ${original_branch}" | tee -a "$logfile"

  if ! run_git_with_logging "GIT CHECKOUT" "$logfile" checkout "${tgt_branch}"; then
    err_tee "[FAIL] Failed to checkout ${tgt_branch} branch"
    return 1
  fi
  _cp_did_checkout_target=1

  log_section_end "GIT CHECKOUT TARGET" "$logfile" "0"
  echo "" | tee -a "$logfile"
}

# Check the file set the pick will land against the dev-only and local-only guards.
# Returns 0 proceed, 1 abort (reported), 2 stop cleanly (user declined); the target
# branch is already left on every non-zero return.
#   _step_pick_guards <commit_hash> <original_branch> <only_count> [selected_file...]
_step_pick_guards() {
  local commit_hash="$1" original_branch="$2" only_count="$3"
  shift 3
  local -a _sel_files=("$@")
  local dev_file
  # File set the pick will actually land: the --only selection when partial,
  # otherwise the whole commit. Both guards below check this set, so a
  # dev-only or local-only file that --only excludes no longer warns/blocks.
  local _pick_files_nl
  if [[ ${only_count} -gt 0 ]]; then
    _pick_files_nl=$(printf '%s\n' "${_sel_files[@]}")
  else
    _pick_files_nl=$(git show "${commit_hash}" --name-only --format="")
  fi

  # Check if the incoming file set modifies dev-only files (configurable warning)
  if [[ -n "${CGW_DEV_ONLY_FILES}" ]]; then
    local has_excluded_files=0
    local -a _dev_arr=()
    read -r -a _dev_arr <<<"${CGW_DEV_ONLY_FILES}" || true
    # Use grep -xF (exact, fixed-string, full-line match) so filenames with
    # regex metacharacters (dots, brackets, plus signs) are not misinterpreted,
    # and 'tests/' does not match 'more_tests/'.
    for dev_file in "${_dev_arr[@]+"${_dev_arr[@]}"}"; do
      if grep -qxF "${dev_file}" <<<"${_pick_files_nl}"; then
        has_excluded_files=1
        break
      fi
    done

    if [[ ${has_excluded_files} -eq 1 ]]; then
      echo "[!] WARNING: This commit modifies configured dev-only files"
      echo "Dev-only files (CGW_DEV_ONLY_FILES):"
      for dev_file in "${_dev_arr[@]+"${_dev_arr[@]}"}"; do
        grep -xF "${dev_file}" <<<"${_pick_files_nl}" || true
      done
      echo ""
      if ! cgw_confirm "Continue anyway?" --non-interactive abort; then
        echo ""
        log_message "Cherry-pick cancelled" "${logfile}"
        _cp_return_to_original "${original_branch}"
        return 2
      fi
    fi
  fi

  # Refuse to cherry-pick a change set that carries local-only files onto this
  # branch (they must not enter shared history). Partial picks guard only the
  # selected subset. Override with CGW_ALLOW_LOCAL_FILES_IN_MERGE=1.
  local _guard_failed=0
  if [[ ${only_count} -gt 0 ]]; then
    cgw_guard_incoming_local_files list "${_sel_files[@]}" || _guard_failed=1
  else
    cgw_guard_incoming_local_files cherry-pick "${commit_hash}" || _guard_failed=1
  fi
  if [[ ${_guard_failed} -eq 1 ]]; then
    log_message "Cherry-pick cancelled (local-only files)" "${logfile}"
    _cp_return_to_original "${original_branch}"
    return 1
  fi
}

# [6/6] Partial pick (--only): apply without committing, drop unselected paths,
# commit the rest under the original message plus a partial-pick note.
# Returns 1, after reporting and leaving the target branch, on any failure.
#   _step_partial_pick <commit_hash> <original_branch> <record_origin 0|1> <only_count> <only_path>... <skip_file>...
_step_partial_pick() {
  local commit_hash="$1" original_branch="$2" record_origin="$3" only_count="$4"
  shift 4
  local -a only_paths=("${@:1:${only_count}}")
  shift "${only_count}"
  local -a _skip_files=("$@")
  # Partial pick: apply without committing, drop unselected paths, commit
  # the rest under the original message plus a partial-pick note.
  if ! run_git_with_logging "GIT CHERRY-PICK NO-COMMIT" "$logfile" cherry-pick --no-commit "${commit_hash}"; then
    log_section_end "GIT CHERRY-PICK" "$logfile" "1"
    if [[ "${GIT_EXIT_CODE}" -eq "${CGW_RC_INDEX_LOCKED}" ]]; then
      # git never ran: nothing to abort or reset.
      err_tee "[FAIL] Cherry-pick not attempted: index.lock refused (see [cgw-lock] message above)"
      _cp_return_to_original "${original_branch}"
      return 1
    fi
    if _cp_report_if_refused "${original_branch}"; then
      return 1
    fi
    echo "" | tee -a "$logfile"
    err_tee "[FAIL] Partial cherry-pick hit conflicts -- aborting, nothing applied"
    err_tee "  A partial pick has no conflict hand-over: run a full pick (its conflict"
    err_tee "  flow pauses for manual resolution), or pick by hand:"
    err_tee "    git cherry-pick -n ${commit_hash}   # then resolve, prune paths, commit"
    if ! git cherry-pick --abort 2>/dev/null; then
      # --abort refuses after a --no-commit conflict; restore manually.
      # Safe: pre-op validation guaranteed a clean tree, so HEAD is the
      # exact pre-pick state and nothing but the failed pick is discarded.
      git cherry-pick --quit 2>/dev/null || true
      git reset --hard HEAD >/dev/null 2>&1 || true
    fi
    _cp_return_to_original "${original_branch}"
    return 1
  fi

  # Drop unselected paths from index and working tree. Pre-op validation
  # guarantees the tree was clean, so every change present came from this
  # pick; restoring a skipped path can never lose unrelated work.
  local _drop
  for _drop in "${_skip_files[@]+"${_skip_files[@]}"}"; do
    git reset -q HEAD -- "${_drop}" 2>/dev/null || true
    if git cat-file -e "HEAD:${_drop}" 2>/dev/null; then
      if ! git checkout -q HEAD -- "${_drop}"; then
        err_tee "[FAIL] Could not restore ${_drop} while dropping unselected paths -- aborting, nothing applied"
        git cherry-pick --quit 2>/dev/null || true
        git reset --hard HEAD >/dev/null 2>&1 || true # tree was clean before the pick
        _cp_return_to_original "${original_branch}"
        return 1
      fi
    else
      rm -f -- "${_drop}" # the commit added this file; it wasn't selected
    fi
  done

  if git diff --cached --quiet; then
    log_section_end "GIT CHERRY-PICK" "$logfile" "1"
    err_tee "[FAIL] Selected path(s) produce no change on this branch (already applied?)"
    git cherry-pick --quit 2>/dev/null || true
    _cp_return_to_original "${original_branch}"
    return 1
  fi

  local _orig_msg _short_hash _full_hash
  local -a _origin_trailer=()
  _orig_msg=$(git log -1 --format=%B "${commit_hash}")
  _short_hash=$(git rev-parse --short "${commit_hash}")
  # Same trailer `git cherry-pick -x` writes, so partial picks stay traceable too.
  if [[ ${record_origin} -eq 1 ]]; then
    _full_hash=$(git rev-parse "${commit_hash}")
    _origin_trailer=(-m "(cherry picked from commit ${_full_hash})")
  fi
  if ! run_git_with_logging "GIT COMMIT PARTIAL PICK" "$logfile" commit \
    -m "${_orig_msg}" \
    -m "(partial cherry-pick of ${_short_hash} -- only: ${only_paths[*]})" \
    ${_origin_trailer[@]+"${_origin_trailer[@]}"}; then
    log_section_end "GIT CHERRY-PICK" "$logfile" "1"
    err_tee "[FAIL] Committing the partial pick failed -- check output above"
    return 1
  fi
  return 0
}

# A failed pick that left no CHERRY_PICK_HEAD, no conflict and no change to the index
# or tracked files was refused by git before it applied anything (an untracked file in
# the way, for example). That is neither a conflict nor an empty pick, and there is
# nothing to abort or reset. A --no-commit pick never writes CHERRY_PICK_HEAD, and with
# rerere.autoUpdate its conflicts leave no unmerged entry, so the tree must also match
# HEAD (pre-op validation guaranteed it clean) before the failure counts as a refusal.
# Returns 0 after reporting a refusal, 1 when the failure is something else.
#   _cp_report_if_refused <original_branch>
_cp_report_if_refused() {
  git rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null 2>&1 && return 1
  cgw_stopped_on_conflicts && return 1
  git diff --quiet HEAD -- 2>/dev/null || return 1
  echo "" | tee -a "$logfile"
  err_tee "[FAIL] CHERRY-PICK REFUSED: git stopped before applying anything (see the error above)"
  err_tee "  Nothing was applied. Fix what git reports above (for example, move or commit"
  err_tee "  the files it names), then pick again."
  _cp_return_to_original "$1"
  return 0
}

# [6/6] Full pick: cherry-pick the whole commit. Returns 1 on every non-success
# path, including the paused conflict hand-over (the EXIT trap is disarmed there).
#   _step_full_pick <commit_hash> <original_branch> <tgt_branch> <record_origin 0|1> <backup_tag>
_step_full_pick() {
  local commit_hash="$1" original_branch="$2" tgt_branch="$3" record_origin="$4" backup_tag="$5"
  local -a _pick_flags=()
  [[ ${record_origin} -eq 1 ]] && _pick_flags=(-x)
  if ! run_git_with_logging "GIT CHERRY-PICK COMMIT" "$logfile" cherry-pick ${_pick_flags[@]+"${_pick_flags[@]}"} "${commit_hash}"; then
    log_section_end "GIT CHERRY-PICK" "$logfile" "1"
    if [[ "${GIT_EXIT_CODE}" -eq "${CGW_RC_INDEX_LOCKED}" ]]; then
      # git never ran: not "already applied" and not a conflict -- no abort/reset.
      err_tee "[FAIL] Cherry-pick not attempted: index.lock refused (see [cgw-lock] message above)"
      _cp_return_to_original "${original_branch}"
      return 1
    fi

    # Detect redundant/empty cherry-pick (commit was already applied on this branch)
    local unmerged_count
    unmerged_count=$(git status --porcelain | grep -cE '^(U.|.U|AA|DD)' || true)
    if _cp_report_if_refused "${original_branch}"; then
      return 1
    fi
    if git diff --cached --quiet && [[ ${unmerged_count} -eq 0 ]]; then
      err_tee "[FAIL] Commit ${commit_hash} produces no changes on ${tgt_branch} (already applied?)"
      git cherry-pick --abort 2>/dev/null || git reset --hard HEAD 2>/dev/null || true
      _cp_return_to_original "${original_branch}"
      return 1
    fi

    echo "" | tee -a "$logfile"
    echo "[!] Cherry-pick conflicts detected - analyzing..." | tee -a "$logfile"

    # A manual-resolution halt deliberately leaves the pick paused on ${tgt_branch}: disarm only the
    # EXIT trap (which would abort it). INT/TERM keep the cleanup, so Ctrl-C still restores the branch.
    trap - EXIT
    if ! cgw_resolve_safe_conflicts cherry-pick "${original_branch}"; then
      return 1
    fi

    # All conflicts auto-resolved; cherry-pick is still paused — user must --continue.
    echo "" | tee -a "$logfile"
    echo "[OK] All conflicts auto-resolved. To complete the cherry-pick:" | tee -a "$logfile"
    echo "  git cherry-pick --continue" | tee -a "$logfile"
    echo "Backup available: git reset --hard ${backup_tag}" | tee -a "$logfile"
    return 1
  fi
  return 0
}

# Print the closing summary and next steps.
#   _print_summary <commit_hash> <backup_tag> <only_count> <sel_count> <all_count>
_print_summary() {
  local commit_hash="$1" backup_tag="$2" only_count="$3" sel_count="$4" all_count="$5"
  {
    echo "========================================"
    echo "[CHERRY-PICK SUMMARY]"
    echo "========================================"
  } | tee -a "$logfile"
  echo "[OK] CHERRY-PICK SUCCESSFUL" | tee -a "$logfile"
  echo "" | tee -a "$logfile"
  local line
  line="$(git log -1 --oneline)"
  echo "  Cherry-picked: ${line}" | tee -a "${logfile}"
  echo "  Original commit: ${commit_hash}" | tee -a "$logfile"
  if [[ ${only_count} -gt 0 ]]; then
    echo "  Partial pick: ${sel_count} of ${all_count} file(s) (--only)" | tee -a "$logfile"
  fi
  echo "  Backup tag: ${backup_tag}" | tee -a "$logfile"
  echo "" | tee -a "$logfile"
  echo "Next steps:" | tee -a "$logfile"
  echo "  1. Review: git show HEAD" | tee -a "$logfile"
  echo "  2. Push: ./scripts/git/push_validated.sh" | tee -a "$logfile"
  echo "  Rollback: git reset --hard ${backup_tag}" | tee -a "$logfile"
  {
    echo ""
    echo "End Time: $(date)"
  } | tee -a "$logfile"
  echo "" | tee -a "$logfile"
  echo "Full log: $logfile"
}

main() {
  local non_interactive=0
  local dry_run=0
  local commit_hash_flag=""
  local only_paths=()
  local record_origin=1
  local src_branch="${CGW_SOURCE_BRANCH}"
  local tgt_branch="${CGW_TARGET_BRANCH}"

  while [[ $# -gt 0 ]]; do
    case "${1}" in
      --help | -h)
        _usage
        exit 0
        ;;
      --non-interactive)
        non_interactive=1
        cgw_set_non_interactive
        ;;
      --dry-run) dry_run=1 ;;
      --no-x) record_origin=0 ;;
      --commit)
        commit_hash_flag="${2:-}"
        shift
        ;;
      --only)
        if [[ -z "${2:-}" ]] || [[ "${2:0:2}" == "--" ]]; then
          err "--only requires a pathspec argument"
          exit 1
        fi
        only_paths+=("$2")
        shift
        ;;
      --source)
        src_branch="${2:-}"
        if [[ -z "${src_branch}" ]]; then
          err "--source requires a branch name"
          exit 1
        fi
        shift
        ;;
      --target)
        tgt_branch="${2:-}"
        if [[ -z "${tgt_branch}" ]]; then
          err "--target requires a branch name"
          exit 1
        fi
        shift
        ;;
      *)
        err "Unknown flag: $1"
        exit 1
        ;;
    esac
    shift
  done

  [[ "${CGW_NON_INTERACTIVE:-0}" == "1" ]] && non_interactive=1

  validate_branch_pair "${src_branch}" "${tgt_branch}"

  {
    echo "========================================="
    echo "Cherry-Pick Commits Log"
    echo "========================================="
    echo "Start Time: $(date)"
    echo "Working Directory: ${PROJECT_ROOT}"
  } >"$logfile"

  echo "=== Cherry-Pick Commits: ${src_branch} -> ${tgt_branch} ===" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  # [1/6] Run validation
  cgw_run_pre_op_validation "cherry-pick" "${src_branch}" "${tgt_branch}" "$logfile" || exit 1
  echo "" | tee -a "$logfile"

  # [2/6] Store current branch and checkout target
  _step_checkout_target "${tgt_branch}" || exit 1
  local original_branch="${_cp_original_branch}"

  # [3/6] Show recent source branch commits
  if [[ -z "${commit_hash_flag}" ]]; then
    echo "[3/6] Recent commits on ${src_branch} branch:"
    echo "===================================="
    git log "${src_branch}" --oneline -20 --no-merges
    echo "===================================="
    echo ""
  fi

  # [4/6] Get commit hash
  local commit_hash
  if [[ -n "${commit_hash_flag}" ]]; then
    commit_hash="${commit_hash_flag}"
    echo "[4/6] Using --commit: ${commit_hash}" | tee -a "$logfile"
  elif [[ ${non_interactive} -eq 1 ]]; then
    echo "[FAIL] [Non-interactive] --commit <hash> is required" >&2
    _cp_return_to_original "${original_branch}"
    exit 1
  else
    echo "[4/6] Select commit to cherry-pick..."
    echo ""
    read -e -r -p "Enter commit hash (or 'cancel' to abort): " commit_hash

    if [[ "${commit_hash}" == "cancel" ]]; then
      echo ""
      log_message "Cherry-pick cancelled" "${logfile}"
      _cp_return_to_original "${original_branch}"
      exit 0
    fi
  fi

  if ! git rev-parse "${commit_hash}" >/dev/null 2>&1; then
    log_message "[FAIL] ERROR: Invalid commit hash: ${commit_hash}" "${logfile}"
    _cp_return_to_original "${original_branch}"
    exit 1
  fi

  # Validate commit is on source branch
  if ! git merge-base --is-ancestor "${commit_hash}" "${src_branch}" 2>/dev/null; then
    echo "[!] WARNING: ${commit_hash} is not an ancestor of ${src_branch}" | tee -a "$logfile"
    if ! cgw_confirm "Continue anyway?" --non-interactive abort; then
      log_message "Cherry-pick cancelled" "${logfile}"
      _cp_return_to_original "${original_branch}"
      exit 0
    fi
  fi

  echo ""
  echo "Selected commit:"
  git log "${commit_hash}" --oneline -1
  echo ""
  echo "Commit details:"
  git show "${commit_hash}" --stat
  echo ""

  # --only: partition the commit's files into picked vs skipped. git itself
  # applies the pathspecs (globs, dirs, :(...) magic all work), so selection
  # semantics match every other git path argument.
  local -a _all_files=() _sel_files=() _skip_files=()
  if [[ ${#only_paths[@]} -gt 0 ]]; then
    # A merge commit lists no files here, and git cherry-pick needs -m (which this script
    # never passes) to pick one: refuse with the reason, not with "--only matched no files".
    if git rev-parse --verify --quiet "${commit_hash}^2" >/dev/null; then
      err_tee "[FAIL] ${commit_hash} is a merge commit: --only cannot pick part of a merge"
      err_tee "  Pick the commits the merge brought in, one at a time, with --commit <sha> --only <path>"
      _cp_return_to_original "${original_branch}"
      exit 1
    fi
    local _pf
    while IFS= read -r -d '' _pf; do
      _all_files+=("${_pf}")
    done < <(git diff-tree --root --no-commit-id --name-only -r -z "${commit_hash}")
    while IFS= read -r -d '' _pf; do
      _sel_files+=("${_pf}")
    done < <(git diff-tree --root --no-commit-id --name-only -r -z "${commit_hash}" -- "${only_paths[@]}")

    if [[ ${#_sel_files[@]} -eq 0 ]]; then
      err_tee "[FAIL] --only matched no files in ${commit_hash}"
      err_tee "  Commit touches: ${_all_files[*]+"${_all_files[*]}"}"
      _cp_return_to_original "${original_branch}"
      exit 1
    fi

    local _af _matched
    for _af in "${_all_files[@]}"; do
      _matched=0
      for _pf in "${_sel_files[@]}"; do
        if [[ "${_af}" == "${_pf}" ]]; then
          _matched=1
          break
        fi
      done
      [[ ${_matched} -eq 0 ]] && _skip_files+=("${_af}")
    done

    echo "Partial pick (--only): ${#_sel_files[@]} of ${#_all_files[@]} file(s)" | tee -a "$logfile"
    for _pf in "${_sel_files[@]}"; do
      echo "  + ${_pf}" | tee -a "$logfile"
    done
    for _af in "${_skip_files[@]+"${_skip_files[@]}"}"; do
      echo "  - ${_af} (skipped)" | tee -a "$logfile"
    done
    echo ""
  fi

  if [[ ${dry_run} -eq 1 ]]; then
    echo "=== DRY RUN -- no changes made ===" | tee -a "$logfile"
    if [[ ${#only_paths[@]} -gt 0 ]]; then
      echo "Would partially cherry-pick ${commit_hash} (${#_sel_files[@]} of ${#_all_files[@]} files)" | tee -a "$logfile"
    else
      echo "Would cherry-pick: ${commit_hash}" | tee -a "$logfile"
    fi
    _cp_return_to_original "${original_branch}"
    exit 0
  fi

  # File set the pick will actually land is checked by the guards (dev-only, local-only).
  _step_pick_guards "${commit_hash}" "${original_branch}" "${#only_paths[@]}" "${_sel_files[@]+"${_sel_files[@]}"}" || exit $((${?} == 2 ? 0 : 1))

  # [5/6] Create backup tag
  log_section_start "CREATE BACKUP TAG" "$logfile"

  cgw_create_backup_tag cherry-pick
  local backup_tag="${CGW_BACKUP_TAG}"
  log_section_end "CREATE BACKUP TAG" "$logfile" "0"
  echo "" | tee -a "$logfile"

  # [6/6] Cherry-pick
  log_section_start "GIT CHERRY-PICK" "$logfile"

  if [[ ${#only_paths[@]} -gt 0 ]]; then
    _step_partial_pick "${commit_hash}" "${original_branch}" "${record_origin}" "${#only_paths[@]}" "${only_paths[@]}" "${_skip_files[@]+"${_skip_files[@]}"}" || exit 1
  else
    _step_full_pick "${commit_hash}" "${original_branch}" "${tgt_branch}" "${record_origin}" "${backup_tag}" || exit 1
  fi

  trap - EXIT INT TERM
  log_section_end "GIT CHERRY-PICK" "$logfile" "0"
  echo "" | tee -a "$logfile"
  _print_summary "${commit_hash}" "${backup_tag}" "${#only_paths[@]}" "${#_sel_files[@]}" "${#_all_files[@]}"
}

main "$@"
