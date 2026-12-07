#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# merge_with_validation.sh - Safe merge from source to target branch
# Purpose: Merge with validation, conflict auto-resolution, and CI policy check
# Usage: ./scripts/git/merge_with_validation.sh [OPTIONS]
#
# Globals:
#   SCRIPT_DIR            - Directory containing this script
#   PROJECT_ROOT          - Auto-detected git repo root (set by _config.sh)
#   logfile               - Set by init_logging
#   CGW_SOURCE_BRANCH     - Source branch (default: development)
#   CGW_TARGET_BRANCH     - Target branch (default: main)
#   CGW_DOCS_PATTERN      - Regex for allowed doc filenames (empty = skip validation)
#   CGW_CLEANUP_TESTS     - Remove tests/ from target if gitignored (0=disabled)
# Arguments:
#   --non-interactive   Skip all prompts (aborts on unexpected state)
#   --dry-run           Show what would happen without making changes
#   --source <branch>   Override source branch for this invocation
#   --target <branch>   Override target branch for this invocation
#   -h, --help          Show help
# Returns:
#   0 on successful merge, 1 on any failure

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_confirm cgw_create_backup_tag cgw_guard_incoming_local_files cgw_require_clean_tree
  cgw_resolve_safe_conflicts cgw_run_pre_op_validation cgw_set_non_interactive
  cgw_set_reflog_action cgw_stopped_on_conflicts)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match merge_with_validation.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done
cgw_set_reflog_action "merge_with_validation"

init_logging "merge_with_validation"
ensure_no_stale_index_lock || exit 1

# ============================================================================
# CLEANUP TRAP
# ============================================================================

_merge_original_branch=""
_merge_did_checkout_target=0
_merge_refused=0

_cleanup_merge() {
  local current
  current=$(git branch --show-current 2>/dev/null || true)
  if git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
    echo "" >&2
    if [[ ${_merge_refused} -eq 1 ]]; then
      # git refused the merge (a hook, for example): committing it would override the
      # refusal, so never point at commit_enhanced.sh here.
      echo "[!] Refused merge still in progress -- you are on branch: ${current}" >&2
      echo "  Abort it: git merge --abort && git checkout ${_merge_original_branch}" >&2
      return 0
    fi
    echo "[!] Merge paused for conflict resolution -- you are on branch: ${current}" >&2
    echo "  Resolve conflicts, stage them, and complete with: ./scripts/git/commit_enhanced.sh" >&2
    echo "  Or abort the merge: git merge --abort && git checkout ${_merge_original_branch}" >&2
    return 0
  fi
  if [[ ${_merge_did_checkout_target} -eq 1 ]] && [[ -n "${_merge_original_branch}" ]] &&
    [[ "${current}" != "${_merge_original_branch}" ]]; then
    echo "" >&2
    echo "[!] Interrupted -- you are on branch: ${current}" >&2
    echo "  Returning to: ${_merge_original_branch}" >&2
    git checkout "${_merge_original_branch}" 2>/dev/null || true
  fi
}
trap _cleanup_merge EXIT INT TERM

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

# validate_docs_ci_policy - Check docs/ files against CGW_DOCS_PATTERN.
# Skipped entirely when CGW_DOCS_PATTERN is empty.
# Arguments:
#   $1 - "committed" or "staged"
#   $2 - original_branch (for rollback on failure)
validate_docs_ci_policy() {
  local check_mode="$1"
  local original_branch="$2"

  # Skip if no pattern configured
  if [[ -z "${CGW_DOCS_PATTERN}" ]]; then
    echo "  (docs CI validation skipped -- CGW_DOCS_PATTERN not set in .cgw.conf)" | tee -a "$logfile"
    return 0
  fi

  echo ""
  echo "[6/7] Validating documentation files against CI policy..."

  local docs_validation_failed=0

  if [[ "${check_mode}" == "committed" ]]; then
    while IFS= read -r doc_file; do
      [[ -z "${doc_file}" ]] && continue
      local doc_name
      doc_name=$(basename "${doc_file}")
      if ! [[ "${doc_name}" =~ ${CGW_DOCS_PATTERN} ]]; then
        if git diff --diff-filter=A --name-only HEAD~1 HEAD -- "${doc_file}" | grep -q .; then
          err_tee "[FAIL] ERROR: Unauthorized doc file: ${doc_file}"
          echo "   Not in CGW_DOCS_PATTERN allowlist" | tee -a "$logfile"
          docs_validation_failed=1
        fi
      fi
    done < <(git diff --name-only HEAD~1 HEAD | grep "^docs/" || true)
  else
    while IFS= read -r doc_file; do
      [[ -z "${doc_file}" ]] && continue
      local doc_name
      doc_name=$(basename "${doc_file}")
      if ! [[ "${doc_name}" =~ ${CGW_DOCS_PATTERN} ]]; then
        err_tee "[FAIL] ERROR: Unauthorized doc file: ${doc_file}"
        echo "   Not in CGW_DOCS_PATTERN allowlist" | tee -a "$logfile"
        docs_validation_failed=1
      fi
    done < <(git diff --cached --name-only --diff-filter=A | grep "^docs/" || true)
  fi

  if [[ ${docs_validation_failed} -eq 1 ]]; then
    echo "" | tee -a "$logfile"
    err_tee "[FAIL] CI POLICY VIOLATION: Unauthorized documentation detected"
    local undo_failed=0
    if [[ "${check_mode}" == "committed" ]]; then
      echo "Rolling back merge..." | tee -a "$logfile"
      if ! git reset --hard HEAD~1 >>"$logfile" 2>&1; then
        err_tee "[FAIL] Could not roll back the merge commit -- ${CGW_TARGET_BRANCH} still contains it"
        echo "   Inspect with: git log --oneline -3; undo with ./scripts/git/rollback_merge.sh" | tee -a "$logfile"
        undo_failed=1
      fi
    else
      echo "Aborting merge..." | tee -a "$logfile"
      if ! git merge --abort >>"$logfile" 2>&1; then
        err_tee "[FAIL] Could not abort the in-progress merge"
        echo "   Run manually: git merge --abort" | tee -a "$logfile"
        undo_failed=1
      fi
    fi
    if ! git checkout "${original_branch}" >>"$logfile" 2>&1; then
      err_tee "[FAIL] Could not return to ${original_branch} -- you are still on $(git branch --show-current)"
      undo_failed=1
    fi
    [[ ${undo_failed} -eq 1 ]] && echo "   Repository state needs manual attention (see log: ${logfile})" | tee -a "$logfile"
    exit 1
  fi
  echo "[OK] Documentation validation passed" | tee -a "$logfile"
}

# cleanup_tests_dir - Remove tests/ from target branch if gitignored.
# Controlled by CGW_CLEANUP_TESTS (default: 0 = disabled).
# Arguments:
#   $1 - "amend" or "stage"
cleanup_tests_dir() {
  local commit_mode="$1"
  local _tgt="${2:-${CGW_TARGET_BRANCH}}"

  # Skip unless explicitly enabled
  if [[ "${CGW_CLEANUP_TESTS}" != "1" ]]; then
    return 0
  fi

  echo ""
  echo "[6.5/7] Checking tests/ directory policy..."

  if grep -q "^tests/\$" .gitignore 2>/dev/null; then
    if [[ -d "tests" ]]; then
      echo "[!] Removing tests/ directory from ${_tgt} branch (per .gitignore policy)" | tee -a "$logfile"
      if git rm -r tests >>"$logfile" 2>&1; then
        echo "[OK] Removed tests/ directory" | tee -a "$logfile"
        if [[ "${commit_mode}" == "amend" ]]; then
          if ! git commit --amend --no-edit >>"$logfile" 2>&1; then
            err_tee "[FAIL] Could not amend the merge commit after removing tests/"
            echo "   The removal is staged: finish with: git commit --amend --no-edit" | tee -a "$logfile"
            exit 1
          fi
        else
          if ! git add -u >>"$logfile" 2>&1; then
            err_tee "[FAIL] Could not stage the removal of tests/"
            exit 1
          fi
        fi
      else
        err_tee "[FAIL] ERROR: Failed to remove tests/ directory"
      fi
    else
      echo "[OK] No tests/ directory found" | tee -a "$logfile"
    fi
  else
    echo "[OK] tests/ is tracked in git -- keeping on ${_tgt}" | tee -a "$logfile"
  fi
}

main() {
  local dry_run=0
  local src_branch="${CGW_SOURCE_BRANCH}"
  local tgt_branch="${CGW_TARGET_BRANCH}"

  while [[ $# -gt 0 ]]; do
    case "${1}" in
      --help | -h)
        echo "Usage: ./scripts/git/merge_with_validation.sh [OPTIONS]"
        echo ""
        echo "Safely merge source branch into target with conflict resolution."
        echo ""
        echo "Options:"
        echo "  --non-interactive      Skip all prompts (aborts on unexpected state)"
        echo "  --dry-run              Show commits/files that would be merged"
        echo "  --source <branch>      Override source branch for this invocation"
        echo "  --target <branch>      Override target branch for this invocation"
        echo "  -h, --help             Show this help"
        echo ""
        echo "Configuration:"
        echo "  CGW_SOURCE_BRANCH    Source branch (default: development)"
        echo "  CGW_TARGET_BRANCH    Target branch (default: main)"
        echo "  CGW_DOCS_PATTERN     Regex for allowed doc filenames (default: empty = skip)"
        echo "  CGW_CLEANUP_TESTS    Remove tests/ from target if gitignored (default: 0)"
        echo ""
        echo "Examples:"
        echo "  # Default: merge development -> main"
        echo "  ./scripts/git/merge_with_validation.sh"
        echo ""
        echo "  # Override: merge feature/x -> release/y"
        echo "  ./scripts/git/merge_with_validation.sh --source feature/x --target release/y"
        echo ""
        echo "Environment:"
        echo "  CGW_NON_INTERACTIVE=1        Same as --non-interactive"
        echo "  CGW_NON_INTERACTIVE=0        Read answers from stdin (piped answers are ignored otherwise)"
        echo "  CGW_DOCS_PATTERN=<regex>     Override docs allowlist pattern"
        exit 0
        ;;
      --non-interactive)
        cgw_set_non_interactive
        ;;
      --dry-run) dry_run=1 ;;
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

  validate_branch_pair "${src_branch}" "${tgt_branch}"

  local branch_label="${src_branch} -> ${tgt_branch}"
  if [[ "${src_branch}" != "${CGW_SOURCE_BRANCH}" ]] || [[ "${tgt_branch}" != "${CGW_TARGET_BRANCH}" ]]; then
    branch_label="${src_branch} -> ${tgt_branch} (overridden)"
  fi

  {
    echo "========================================="
    echo "Merge With Validation Log"
    echo "========================================="
    echo "Start Time: $(date)"
    echo "Working Directory: ${PROJECT_ROOT}"
  } >"$logfile"

  echo "=== Safe Merge: ${branch_label} ===" | tee -a "$logfile"
  echo "" | tee -a "$logfile"
  echo "Workflow Log: ${logfile}" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  if [[ ${dry_run} -eq 1 ]]; then
    echo "=== DRY RUN MODE -- no changes will be made ===" | tee -a "$logfile"
    echo "Would merge: ${src_branch} -> ${tgt_branch}" | tee -a "$logfile"
    echo "Commits to merge:" | tee -a "$logfile"
    git log "${tgt_branch}..${src_branch}" --oneline | tee -a "$logfile"
    echo ""
    echo "Files that would change:" | tee -a "$logfile"
    git diff --name-status "${tgt_branch}..${src_branch}" | tee -a "$logfile"
    exit 0
  fi

  # [0.5/7] Preflight: a dirty working tree makes the target-branch checkout
  # (or the merge itself) fail with a raw git error mid-flow -- the observed
  # pattern is a first-attempt failure that succeeds only after a manual
  # stash. Fail fast here, with the exact wrapper-native recovery sequence.
  # Untracked files are excluded: they rarely block checkout/merge, and
  # git's own overwrite protection still guards the rare case.
  cgw_require_clean_tree --on-dirty fail --reason "merge needs a clean tree" || exit 1

  # [1/7] Run validation
  cgw_run_pre_op_validation "merge" "${src_branch}" "${tgt_branch}" "$logfile" || exit 1
  echo "" | tee -a "$logfile"

  # [2/7] Store current branch and checkout target
  log_section_start "GIT CHECKOUT TARGET" "$logfile"

  local original_branch
  original_branch=$(git branch --show-current)
  _merge_original_branch="${original_branch}"
  echo "Current branch: ${original_branch}" | tee -a "$logfile"

  if [[ "${original_branch}" == "${tgt_branch}" ]]; then
    err_tee "[FAIL] ERROR: Already on ${tgt_branch} branch"
    echo "  Run this script from ${src_branch} branch" | tee -a "$logfile"
    exit 1
  elif [[ "${original_branch}" != "${src_branch}" ]]; then
    echo "[!] WARNING: Not on ${src_branch} branch" | tee -a "$logfile"
    echo "  Current: ${original_branch}" | tee -a "$logfile"

    if ! cgw_confirm "Continue anyway?" --default no --non-interactive abort; then
      echo "  Aborted" | tee -a "$logfile"
      exit 1
    fi
  fi

  if ! run_git_with_logging "GIT CHECKOUT" "$logfile" checkout "${tgt_branch}"; then
    err_tee "[FAIL] Failed to checkout ${tgt_branch} branch"
    exit 1
  fi
  _merge_did_checkout_target=1

  log_section_end "GIT CHECKOUT TARGET" "$logfile" "0"
  echo "" | tee -a "$logfile"

  # Refuse to merge a source branch that would carry local-only files into the
  # target's shared history (commit_enhanced.sh can't unstage from a merge).
  # Run BEFORE creating the backup tag so a refused merge leaves no stray tag (Obs 5).
  if ! cgw_guard_incoming_local_files merge "${src_branch}"; then
    err_tee "[FAIL] Merge aborted: source branch carries local-only files"
    exit 1
  fi

  # [3/7] Create pre-merge backup tag
  log_section_start "CREATE BACKUP TAG" "$logfile"

  cgw_create_backup_tag merge
  local backup_tag="${CGW_BACKUP_TAG}"
  log_section_end "CREATE BACKUP TAG" "$logfile" "0"
  echo "" | tee -a "$logfile"

  # [4/7] Perform merge
  log_section_start "GIT MERGE" "$logfile"

  # Build optional merge strategy flags from config.
  # NOTE: merge.conflictStyle is a git-config setting, not a `git merge` flag --
  # `git merge --conflict=<style>` does not exist and errors with "unknown
  # option". It must be passed as `-c merge.conflictStyle=<style>` *before* the
  # `merge` subcommand (see run_git_with_logging call below).
  local merge_cfg_args=()
  if [[ -n "${CGW_MERGE_CONFLICT_STYLE:-}" ]]; then
    merge_cfg_args+=(-c "merge.conflictStyle=${CGW_MERGE_CONFLICT_STYLE}")
  fi
  local merge_extra_args=()
  if [[ "${CGW_MERGE_IGNORE_WHITESPACE:-0}" == "1" ]]; then
    merge_extra_args+=("-Xignore-space-change")
  fi

  # shellcheck disable=SC2068  # Intentional: empty array expands to zero words (${arr[@]+...} is Bash 3.x portable)
  if run_git_with_logging "GIT MERGE SOURCE" "$logfile" ${merge_cfg_args[@]+"${merge_cfg_args[@]}"} merge "${src_branch}" --no-ff -m "Merge ${src_branch} into ${tgt_branch}" ${merge_extra_args[@]+"${merge_extra_args[@]}"}; then
    echo "[OK] Merge completed without conflicts" | tee -a "$logfile"
    log_section_end "GIT MERGE" "$logfile" "0"

    validate_docs_ci_policy "committed" "${original_branch}"
    cleanup_tests_dir "amend" "${tgt_branch}"

  else
    local merge_exit_code="${GIT_EXIT_CODE:-1}"
    if [[ "${merge_exit_code}" -eq "${CGW_RC_INDEX_LOCKED}" ]]; then
      # git never ran: not a conflict, so no resolve/cleanup/commit -- just stop.
      log_section_end "GIT MERGE" "$logfile" "${merge_exit_code}"
      err_tee "[FAIL] Merge not attempted: index.lock refused (see [cgw-lock] message above)"
      exit 1
    fi
    if ! cgw_stopped_on_conflicts; then
      # git stopped with no conflict (no unmerged entry, nothing rerere resolved): a
      # refusal (a pre-merge-commit hook, for example). Never commit it here: git commit
      # does not run pre-merge-commit, so that would override the hook. Abort and stop.
      _merge_refused=1
      log_section_end "GIT MERGE" "$logfile" "${merge_exit_code}"
      echo "" | tee -a "$logfile"
      err_tee "[FAIL] MERGE REFUSED: git stopped without conflicts (see the error above)"
      if git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 &&
        ! git merge --abort >>"$logfile" 2>&1; then
        err_tee "  [!] Could not abort the merge -- run: git merge --abort"
        exit 1
      fi
      err_tee "  Nothing was merged; ${tgt_branch} is unchanged."
      exit 1
    fi
    echo "" | tee -a "$logfile"
    echo "[!] Merge conflicts detected - analyzing..." | tee -a "$logfile"
    log_section_end "GIT MERGE" "$logfile" "${merge_exit_code}"

    if ! cgw_resolve_safe_conflicts merge "${original_branch}"; then
      exit 1
    fi

    validate_docs_ci_policy "staged" "${original_branch}"
    cleanup_tests_dir "stage" "${tgt_branch}"
    echo "" | tee -a "$logfile"

    # [7/7] Complete the merge
    log_section_start "GIT COMMIT" "$logfile"
    if git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
      if run_git_with_logging "GIT COMMIT MERGE" "$logfile" commit --no-edit; then
        echo "[OK] Merge commit completed" | tee -a "$logfile"
      else
        err_tee "[FAIL] Failed to complete merge commit"
        log_section_end "GIT COMMIT" "$logfile" "1"
        echo "To abort: git merge --abort"
        exit 1
      fi
    fi
    log_section_end "GIT COMMIT" "$logfile" "0"
  fi

  # The merge is complete: stay on the target (the next step is pushing it).
  # The EXIT trap only returns to the original branch after an aborted merge.
  _merge_did_checkout_target=0

  # Success summary
  echo "" | tee -a "$logfile"
  {
    echo "========================================"
    echo "[MERGE SUMMARY]"
    echo "========================================"
  } | tee -a "$logfile"

  echo "[OK] MERGE SUCCESSFUL" | tee -a "$logfile"
  echo "" | tee -a "$logfile"
  line="$(git log -1 --oneline)"
  echo "  Latest commit: ${line}" | tee -a "${logfile}"
  echo "  Backup tag: ${backup_tag}" | tee -a "$logfile"
  echo "" | tee -a "$logfile"
  echo "Next steps:" | tee -a "$logfile"
  echo "  1. Review: git log --oneline -5" | tee -a "$logfile"
  echo "  2. Test your build" | tee -a "$logfile"
  echo "  3. Push: ./scripts/git/push_validated.sh" | tee -a "$logfile"
  echo "  Rollback: ./scripts/git/rollback_merge.sh" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  {
    echo ""
    echo "End Time: $(date)"
  } | tee -a "$logfile"

  echo "" | tee -a "$logfile"
  echo "Full log: $logfile"
}

main "$@"
