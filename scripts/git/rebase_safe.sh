#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# rebase_safe.sh - Safe rebase wrapper with backup tag and validation
# Purpose: Wrap common rebase workflows (rebase onto branch, squash last N commits,
#          abort/continue in-progress rebase) with a backup tag before any
#          destructive operation, pre-rebase pushed-commit detection, and
#          autostash for dirty working trees.
#          See Pro Git Ch3 Rebasing p.101-110, Ch7 Rewriting History p.249-256.
# Usage: ./scripts/git/rebase_safe.sh [OPTIONS]
#
# Globals:
#   SCRIPT_DIR          - Directory containing this script
#   PROJECT_ROOT        - Auto-detected git repo root (set by _config.sh)
#   logfile             - Set by init_logging
#   CGW_TARGET_BRANCH   - Default upstream ref for --onto if not specified
# Arguments:
#   --onto <branch>      Rebase current branch onto this branch (default: CGW_TARGET_BRANCH)
#   --upstream <ref>     With --onto: replay only <ref>..HEAD onto the --onto branch
#                        (git's 3-argument form: git rebase --onto <newbase> <upstream>)
#   --squash-last <N>    Interactive squash of last N commits (opens editor or autosquash)
#   --autosquash         Apply fixup!/squash! commit prefixes automatically
#   --autostash          Auto-stash dirty working tree before rebase (restore after)
#   --abort              Abort an in-progress rebase
#   --continue           Continue after resolving conflicts
#   --skip               Skip the current conflicting commit
#   --non-interactive    Skip confirmation prompts
#   --dry-run            Show what would happen without rebasing
#   -h, --help           Show help
# Returns:
#   0 on success, 1 on failure or conflict

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_classify_conflicts cgw_confirm cgw_create_backup_tag cgw_is_tree_clean cgw_net_git
  cgw_print_conflict_summary cgw_rebase_in_progress cgw_require_clean_tree cgw_rev_count
  cgw_run_with_lock_retry cgw_set_non_interactive cgw_set_reflog_action)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match rebase_safe.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done
cgw_set_reflog_action "rebase_safe"

init_logging "rebase_safe"
ensure_no_stale_index_lock || exit 1

_rebase_original_branch=""
_rebase_stash_created=0

_cleanup_rebase() {
  # Only restore stash if rebase was aborted mid-way and we created one
  if [[ ${_rebase_stash_created} -eq 1 ]]; then
    if git rebase --show-current-patch >/dev/null 2>&1 || cgw_rebase_in_progress; then
      # Rebase still in progress -- don't auto-pop stash, user needs to resolve
      echo "" >&2
      echo "[!] Rebase was interrupted with uncommitted changes stashed." >&2
      echo "  Resolve conflicts, then: git rebase --continue" >&2
      echo "  To restore your stash: git stash pop" >&2
    fi
  fi
}
trap _cleanup_rebase EXIT INT TERM

_show_help() {
  echo "Usage: ./scripts/git/rebase_safe.sh [OPTIONS]"
  echo ""
  echo "Safe rebase wrapper. Creates a backup tag before any destructive operation."
  echo "Warns when commits have already been pushed and asks to confirm; in"
  echo "non-interactive mode that warning cancels the rebase."
  echo ""
  echo "Options:"
  echo "  --onto <branch>      Rebase current branch onto this branch"
  echo "                       (default: ${CGW_TARGET_BRANCH})"
  echo "  --upstream <ref>     With --onto: replay only <ref>..HEAD onto the --onto branch"
  echo "                       (git rebase --onto <newbase> <upstream>, Pro Git p.101-103)"
  echo "  --squash-last <N>    Interactively squash the last N commits"
  echo "  --autosquash         Apply fixup!/squash! commit prefixes automatically"
  echo "                       (used with --squash-last)"
  echo "  --autostash          Auto-stash dirty working tree before rebase"
  echo "  --abort              Abort the current in-progress rebase"
  echo "  --continue           Continue after manually resolving conflicts"
  echo "  --skip               Skip the current conflicting commit"
  echo "  --non-interactive    Skip confirmation prompts"
  echo "  --dry-run            Show what would happen without rebasing"
  echo "  -h, --help           Show this help"
  echo ""
  echo "Examples:"
  echo "  # Rebase feature branch onto main"
  echo "  ./scripts/git/rebase_safe.sh --onto main"
  echo ""
  echo "  # Move client's own commits (everything after 'server') onto main"
  echo "  # (run on the 'client' branch)"
  echo "  ./scripts/git/rebase_safe.sh --onto main --upstream server"
  echo ""
  echo "  # Squash last 3 commits into one (opens editor)"
  echo "  ./scripts/git/rebase_safe.sh --squash-last 3"
  echo ""
  echo "  # Squash with auto-applied fixup!/squash! markers"
  echo "  ./scripts/git/rebase_safe.sh --squash-last 5 --autosquash"
  echo ""
  echo "  # Rebase with dirty working tree (auto-stash)"
  echo "  ./scripts/git/rebase_safe.sh --onto main --autostash"
  echo ""
  echo "  # Abort an in-progress rebase"
  echo "  ./scripts/git/rebase_safe.sh --abort"
  echo ""
  echo "  # Continue after resolving conflicts"
  echo "  ./scripts/git/rebase_safe.sh --continue"
  echo ""
  echo "[!] WARNING: Rebasing rewrites history. Never rebase commits already pushed"
  echo "   to a shared branch. This script will warn you if that is the case."
  echo ""
  echo "Environment:"
  echo "  CGW_REMOTE   Remote name (default: origin)"
}

main() {
  if [[ $# -eq 0 ]] || [[ "${1:-}" == "--help" ]] || [[ "${1:-}" == "-h" ]]; then
    _show_help
    exit 0
  fi

  local onto_ref=""
  local upstream_ref=""
  local squash_last=0
  local autosquash=0
  local autostash=0
  local do_abort=0
  local do_continue=0
  local do_skip=0
  local non_interactive=0
  local dry_run=0

  [[ "${CGW_NON_INTERACTIVE:-0}" == "1" ]] && non_interactive=1

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help | -h)
        _show_help
        exit 0
        ;;
      --onto)
        onto_ref="${2:-}"
        shift
        ;;
      --upstream)
        upstream_ref="${2:-}"
        if [[ -z "${upstream_ref}" ]]; then
          err "--upstream requires a ref"
          exit 1
        fi
        shift
        ;;
      --squash-last)
        squash_last="${2:-0}"
        shift
        ;;
      --autosquash) autosquash=1 ;;
      --autostash) autostash=1 ;;
      --abort) do_abort=1 ;;
      --continue) do_continue=1 ;;
      --skip) do_skip=1 ;;
      --non-interactive)
        non_interactive=1
        cgw_set_non_interactive
        ;;
      --dry-run) dry_run=1 ;;
      *)
        err "Unknown flag: $1"
        echo "Run with --help to see available options" >&2
        exit 1
        ;;
    esac
    shift
  done

  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  {
    echo "========================================="
    echo "Rebase Safe Log"
    echo "========================================="
    echo "Start Time: $(date)"
    echo "Branch: $(git branch --show-current 2>/dev/null || echo 'detached')"
  } >"$logfile"

  # -- Handle in-progress rebase operations ----------------------------------
  if [[ ${do_abort} -eq 1 ]]; then
    _cmd_abort
    return $?
  fi
  if [[ ${do_continue} -eq 1 ]]; then
    _cmd_continue
    return $?
  fi
  if [[ ${do_skip} -eq 1 ]]; then
    _cmd_skip
    return $?
  fi

  # -- Validate: mutually exclusive main operations ---------------------------
  local has_onto=0
  local has_squash=0
  [[ -n "${onto_ref}" ]] && has_onto=1
  [[ "${squash_last}" -gt 0 ]] && has_squash=1

  if [[ ${has_onto} -eq 0 ]] && [[ ${has_squash} -eq 0 ]]; then
    err "Specify an operation: --onto <branch> or --squash-last <N>"
    echo "Run with --help to see available options" >&2
    exit 1
  fi
  if [[ ${has_onto} -eq 1 ]] && [[ ${has_squash} -eq 1 ]]; then
    err "Use either --onto or --squash-last, not both"
    exit 1
  fi

  if [[ -n "${upstream_ref}" ]] && [[ ${has_onto} -eq 0 ]]; then
    err "--upstream only applies together with --onto <branch>"
    exit 1
  fi

  # -- Check for already-active rebase ---------------------------------------
  if cgw_rebase_in_progress; then
    echo "[!] A rebase is already in progress." >&2
    echo "  Resolve conflicts then:" >&2
    echo "    ./scripts/git/rebase_safe.sh --continue" >&2
    echo "    ./scripts/git/rebase_safe.sh --abort" >&2
    exit 1
  fi

  # -- Set default onto_ref ---------------------------------------------------
  if [[ ${has_onto} -eq 1 ]] && [[ -z "${onto_ref}" ]]; then
    onto_ref="${CGW_TARGET_BRANCH}"
    echo "Using default onto ref: ${onto_ref}" | tee -a "$logfile"
  fi

  if [[ ${has_onto} -eq 1 ]]; then
    _cmd_rebase_onto "${onto_ref}" "${autostash}" "${non_interactive}" "${dry_run}" "${upstream_ref}"
  else
    _cmd_squash_last "${squash_last}" "${autosquash}" "${autostash}" "${non_interactive}" "${dry_run}"
  fi
}

# ---------------------------------------------------------------------------
# _count_published — how many of the commits in <base>..HEAD are already
# reachable from a ${CGW_REMOTE} remote-tracking ref (i.e. would rewrite
# published history). Same definition as hooks/pre-rebase.
# Arguments: $1 base — exclusive lower bound of the range to inspect
# Outputs:   the count on stdout (0 when the range cannot be evaluated)
# ---------------------------------------------------------------------------
_count_published() {
  local base="$1" total unpushed
  total=$(git rev-list --count "${base}..HEAD" 2>/dev/null) || {
    echo 0
    return 0
  }
  unpushed=$(git rev-list --count "${base}..HEAD" --not --remotes="${CGW_REMOTE}" 2>/dev/null) || {
    echo 0
    return 0
  }
  echo $((total - unpushed))
}

# ---------------------------------------------------------------------------
# Shared: warn if current branch has commits already pushed to origin
# ---------------------------------------------------------------------------
_check_pushed_commits() {
  local upstream_count="${1}"
  local non_interactive="${2}"

  if [[ "${upstream_count}" -gt 0 ]]; then
    echo "[!] WARNING: ${upstream_count} commit(s) on this branch have already been pushed." | tee -a "$logfile"
    echo "  Rebasing will rewrite history -- you will need to force-push after rebase." | tee -a "$logfile"
    echo "  This is SAFE only on personal/feature branches, NEVER on shared branches." | tee -a "$logfile"
    echo "" | tee -a "$logfile"
    if ! cgw_confirm "Rebase anyway?" --non-interactive abort; then
      echo "Cancelled"
      exit 0
    fi
  fi
}

# ---------------------------------------------------------------------------
# Shared: handle dirty working tree
# ---------------------------------------------------------------------------
_handle_dirty_tree() {
  local autostash="${1}"

  if ! cgw_is_tree_clean; then
    if [[ "${autostash}" -eq 1 ]]; then
      if ! cgw_require_clean_tree --on-dirty stash --stash-msg "rebase_safe auto-stash $(date +%Y%m%d_%H%M%S)"; then
        err "Failed to stash changes -- resolve conflicts first"
        exit 1
      fi
      [[ "${_CGW_TREE_WAS_STASHED:-0}" -eq 1 ]] && _rebase_stash_created=1
    else
      err "Working tree has uncommitted changes. Use --autostash or commit/stash first."
      git diff --stat | head -10 | while IFS= read -r line; do printf '  %s\n' "${line}"; done
      exit 1
    fi
  fi
}

# ---------------------------------------------------------------------------
# _abort_on_lock_refusal — shared exit for "git never ran: index.lock refused".
# Not a conflict and no rebase is in progress, so say so, and give the auto-stash
# back if we made one (git stash pop needs the lock too; if it is still refused the
# user is told how to restore it).
# Globals:   logfile, _rebase_stash_created (read/write)
# Arguments: $1 label — what was being attempted
# Returns:   never (exits 1)
# ---------------------------------------------------------------------------
_abort_on_lock_refusal() {
  err_tee "[FAIL] ${1} not attempted: index.lock refused (see [cgw-lock] message above)"
  _give_back_stash "once the lock clears: "
  echo "Full log: $logfile"
  exit 1
}

# ---------------------------------------------------------------------------
# _abort_if_rebase_not_started — shared exit for "git rebase failed but no rebase
# is in progress": git refused before replaying any commit (a pre-rebase hook, for
# example). That is not a conflict, so --continue advice would be wrong: say what
# happened and give the auto-stash back.
# Globals:   logfile, _rebase_stash_created (read/write)
# Arguments: none
# Returns:   0 when a rebase is in progress (conflicts); otherwise never (exits 1)
# ---------------------------------------------------------------------------
_abort_if_rebase_not_started() {
  cgw_rebase_in_progress && return 0
  echo "" | tee -a "$logfile"
  err_tee "[FAIL] REBASE DID NOT START: git refused before replaying any commit (see the error above)"
  local head_now="" head_before=""
  head_now="$(git rev-parse --verify --quiet HEAD 2>/dev/null)"
  [[ -n "${CGW_BACKUP_TAG:-}" ]] &&
    head_before="$(git rev-parse --verify --quiet "${CGW_BACKUP_TAG}^{commit}" 2>/dev/null)"
  if [[ -z "${head_before}" ]]; then
    echo "  No rebase is in progress." | tee -a "$logfile"
  elif [[ "${head_now}" == "${head_before}" ]]; then
    echo "  No rebase is in progress and the branch is unchanged." | tee -a "$logfile"
  else
    echo "  No rebase is in progress, but HEAD no longer matches the backup tag." | tee -a "$logfile"
    echo "  To restore: git reset --hard ${CGW_BACKUP_TAG}" | tee -a "$logfile"
  fi
  _give_back_stash ""
  echo "Full log: $logfile"
  exit 1
}

# ---------------------------------------------------------------------------
# _note_stash_kept — a rebase stopped part-way (conflicts, or an edit/break step):
# the auto-stash must wait until it finishes, and a later --continue or --abort
# runs in a new process that no longer knows it exists. Say where it is, then
# clear the flag so the EXIT trap does not repeat it.
# Globals:   logfile, _rebase_stash_created (read/write)
# Arguments: none
# ---------------------------------------------------------------------------
_note_stash_kept() {
  [[ ${_rebase_stash_created} -eq 1 ]] || return 0
  _rebase_stash_created=0
  echo "  [!] Your uncommitted changes are stashed -- once the rebase finishes or is aborted: git stash pop" | tee -a "$logfile"
  echo ""
}

# ---------------------------------------------------------------------------
# _give_back_stash — pop the auto-stash this run made, if any.
# Globals:   logfile, _rebase_stash_created (read/write)
# Arguments: $1 hint placed before "git stash pop" when the pop fails
# ---------------------------------------------------------------------------
_give_back_stash() {
  [[ ${_rebase_stash_created} -eq 1 ]] || return 0
  _rebase_stash_created=0
  if git stash pop >>"$logfile" 2>&1; then
    echo "  [OK] Stashed changes restored" | tee -a "$logfile"
  else
    err_tee "  [!] Your uncommitted changes are still stashed -- ${1}git stash pop"
  fi
}

# ---------------------------------------------------------------------------
# Shared: restore stash after successful rebase
# ---------------------------------------------------------------------------
_restore_stash_if_needed() {
  if [[ ${_rebase_stash_created} -eq 1 ]]; then
    echo "" | tee -a "$logfile"
    echo "  Restoring stashed changes..." | tee -a "$logfile"
    if git stash pop 2>&1 | tee -a "$logfile"; then
      _rebase_stash_created=0
      echo "  [OK] Stash restored" | tee -a "$logfile"
    else
      echo "  [!] Stash pop had conflicts -- resolve manually with: git stash show / git stash pop" | tee -a "$logfile"
    fi
  fi
}

# ---------------------------------------------------------------------------
# _cmd_rebase_onto — rebase the current branch onto a target ref.
# Globals:   logfile, _rebase_stash_created (write)
# Arguments: $1 onto_ref        — branch or ref to rebase onto
#            $2 autostash       — 1 to auto-stash dirty tree before rebase
#            $3 non_interactive — 1 to suppress confirmation prompts
#            $4 dry_run         — 1 to preview without rebasing
#            $5 upstream_ref    — optional; replay only <upstream_ref>..HEAD
#                                 (git rebase --onto <onto_ref> <upstream_ref>)
# Returns:   exits 0 on success, 1 on failure
# ---------------------------------------------------------------------------
_cmd_rebase_onto() {
  local onto_ref="$1" autostash="$2" non_interactive="$3" dry_run="$4" upstream_ref="${5:-}"

  echo "=== Rebase onto ${onto_ref} ===" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  local current_branch
  current_branch=$(git branch --show-current 2>/dev/null || true)

  if [[ -z "${current_branch}" ]]; then
    err "Cannot rebase in detached HEAD state. Check out a branch first."
    exit 1
  fi

  # Validate onto_ref
  if ! git rev-parse "${onto_ref}" >/dev/null 2>&1; then
    err "Invalid --onto ref: ${onto_ref}"
    exit 1
  fi

  if [[ -n "${upstream_ref}" ]] && ! git rev-parse --verify --quiet "${upstream_ref}^{commit}" >/dev/null 2>&1; then
    err "Invalid --upstream ref: ${upstream_ref}"
    exit 1
  fi

  # Check if onto_ref is a local or remote branch and fetch latest
  if git rev-parse "${CGW_REMOTE}/${onto_ref}" >/dev/null 2>&1; then
    echo "  Fetching latest ${onto_ref} from ${CGW_REMOTE}..." | tee -a "$logfile"
    cgw_net_git fetch "${CGW_REMOTE}" "${onto_ref}" 2>&1 | tee -a "$logfile" || true
  fi

  # The range being rewritten: <upstream>..HEAD for the 3-argument form,
  # otherwise everything not already on <onto>.
  local range_base="${onto_ref}"
  [[ -n "${upstream_ref}" ]] && range_base="${upstream_ref}"

  # Commits in the rewritten range that are already published on the remote
  local pushed_count
  pushed_count=$(_count_published "${range_base}")

  # Count commits that would be rebased
  local rebase_commit_count
  rebase_commit_count=$(cgw_rev_count "${range_base}" "HEAD" || echo "?")

  local -a rebase_args=("${onto_ref}")
  [[ -n "${upstream_ref}" ]] && rebase_args=(--onto "${onto_ref}" "${upstream_ref}")

  # Show plan
  echo "  Current branch: ${current_branch}" | tee -a "$logfile"
  echo "  Onto:           ${onto_ref} ($(git log -1 --format='%h %s' "${onto_ref}" 2>/dev/null || echo 'unknown'))" | tee -a "$logfile"
  [[ -n "${upstream_ref}" ]] && echo "  Upstream:       ${upstream_ref} (only ${upstream_ref}..HEAD is replayed)" | tee -a "$logfile"
  echo "  Commits to rebase: ${rebase_commit_count}" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  if [[ "${rebase_commit_count}" == "0" ]]; then
    echo "  Already up to date with ${onto_ref} -- nothing to rebase."
    exit 0
  fi

  if [[ "${dry_run}" -eq 1 ]]; then
    echo "--- Dry run: no changes made ---"
    echo "Would run:"
    echo "  git rebase ${rebase_args[*]}"
    if [[ "${pushed_count}" -gt 0 ]]; then
      echo "  (then: git push --force-with-lease -- ${pushed_count} commits already pushed)"
    fi
    exit 0
  fi

  # Warn about pushed commits
  _check_pushed_commits "${pushed_count}" "${non_interactive}"

  # Handle dirty tree
  _handle_dirty_tree "${autostash}"

  # Confirmation
  if ! cgw_confirm "Rebase ${current_branch} onto ${onto_ref}?" --non-interactive accept; then
    echo "Cancelled"
    _restore_stash_if_needed
    exit 0
  fi

  # Create backup
  cgw_create_backup_tag rebase
  echo "  To restore: git reset --hard ${CGW_BACKUP_TAG}" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  log_section_start "GIT REBASE ONTO" "$logfile"

  local rebase_exit=0 rebase_rc=0
  cgw_run_with_lock_retry git rebase "${rebase_args[@]}" 2>&1 | tee -a "$logfile"
  rebase_rc=${PIPESTATUS[0]}
  [[ ${rebase_rc} -ne 0 ]] && rebase_exit=1

  log_section_end "GIT REBASE ONTO" "$logfile" "${rebase_exit}"
  [[ ${rebase_rc} -eq ${CGW_RC_INDEX_LOCKED} ]] && _abort_on_lock_refusal "Rebase"

  if [[ ${rebase_exit} -ne 0 ]]; then
    _abort_if_rebase_not_started
    echo "" | tee -a "$logfile"
    err_tee "[FAIL] REBASE HIT CONFLICTS"
    echo "" | tee -a "$logfile"
    cgw_classify_conflicts || true
    cgw_print_conflict_summary
    echo ""
    echo "  Resolve conflicts, then:"
    echo "    git add <resolved-files>"
    echo "    ./scripts/git/rebase_safe.sh --continue"
    echo ""
    echo "  To abort and restore:"
    echo "    ./scripts/git/rebase_safe.sh --abort"
    echo ""
    # Don't restore stash -- user needs to resolve rebase first
    _note_stash_kept
    echo "Full log: $logfile"
    exit 1
  fi

  _restore_stash_if_needed

  echo "" | tee -a "$logfile"
  echo "[OK] REBASE COMPLETE" | tee -a "$logfile"
  echo "  $(git log -1 --oneline)" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  if [[ "${pushed_count}" -gt 0 ]]; then
    echo "  [!] Your branch was previously pushed -- force-push required:"
    echo "    ./scripts/git/push_validated.sh --force"
    echo ""
  fi

  echo "Full log: $logfile"
}

# ---------------------------------------------------------------------------
# _cmd_squash_last — interactively squash the last N commits on the current branch.
# Globals:   logfile, _rebase_stash_created (write)
# Arguments: $1 squash_n        — number of commits to squash
#            $2 autosquash      — 1 to apply fixup!/squash! prefixes automatically
#            $3 autostash       — 1 to auto-stash dirty tree before rebase
#            $4 non_interactive — 1 to suppress confirmation prompts
#            $5 dry_run         — 1 to preview without rebasing
# Returns:   exits 0 on success, 1 on failure
# ---------------------------------------------------------------------------
_cmd_squash_last() {
  local squash_n="$1" autosquash="$2" autostash="$3" non_interactive="$4" dry_run="$5"

  echo "=== Squash Last ${squash_n} Commits ===" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  local current_branch
  current_branch=$(git branch --show-current 2>/dev/null || true)

  if [[ -z "${current_branch}" ]]; then
    err "Cannot rebase in detached HEAD state. Check out a branch first."
    exit 1
  fi

  # Validate N
  if ! [[ "${squash_n}" =~ ^[0-9]+$ ]] || [[ "${squash_n}" -lt 2 ]]; then
    err "--squash-last requires a number >= 2 (got: ${squash_n})"
    exit 1
  fi

  local commit_count
  commit_count=$(git rev-list --count HEAD 2>/dev/null || echo "0")
  if [[ "${commit_count}" -lt "${squash_n}" ]]; then
    err "Cannot squash ${squash_n} commits -- branch only has ${commit_count} commit(s)"
    exit 1
  fi

  # How many of the last N commits are already published on the remote
  local pushed_count
  pushed_count=$(_count_published "HEAD~${squash_n}")

  # Show commits to be squashed
  echo "  Commits to squash:" | tee -a "$logfile"
  git log --oneline -"${squash_n}" 2>/dev/null | while IFS= read -r line; do printf '    %s\n' "${line}"; done | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  if [[ "${dry_run}" -eq 1 ]]; then
    echo "--- Dry run: no changes made ---"
    local squash_flag=""
    [[ "${autosquash}" -eq 1 ]] && squash_flag=" --autosquash"
    echo "Would run:"
    echo "  git rebase -i${squash_flag} HEAD~${squash_n}"
    if [[ "${pushed_count}" -gt 0 ]]; then
      echo "  (then: git push --force-with-lease -- ${pushed_count} commits already pushed)"
    fi
    exit 0
  fi

  # Warn about pushed commits
  _check_pushed_commits "${pushed_count}" "${non_interactive}"

  # Handle dirty tree
  _handle_dirty_tree "${autostash}"

  if [[ "${autosquash}" -eq 0 ]]; then
    echo "  An editor will open for you to mark commits (squash, fixup, reword, etc.)"
    echo "  Change 'pick' to 'squash' (or 's') to fold a commit into the one above it."
    echo ""
    if ! cgw_confirm "Open interactive rebase for last ${squash_n} commits?" --non-interactive abort; then
      echo "Cancelled"
      _restore_stash_if_needed
      exit 0
    fi
  fi

  # Create backup
  cgw_create_backup_tag rebase
  echo "  To restore: git reset --hard ${CGW_BACKUP_TAG}" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  log_section_start "GIT REBASE INTERACTIVE" "$logfile"

  local rebase_exit=0
  local rebase_args=(-i "HEAD~${squash_n}")
  [[ "${autosquash}" -eq 1 ]] && rebase_args=(-i --autosquash "HEAD~${squash_n}")

  local rebase_rc=0
  # shellcheck disable=SC2068  # Intentional: rebase_args expands correctly
  cgw_run_with_lock_retry git rebase "${rebase_args[@]}" 2>&1 | tee -a "$logfile"
  rebase_rc=${PIPESTATUS[0]}
  [[ ${rebase_rc} -ne 0 ]] && rebase_exit=1

  log_section_end "GIT REBASE INTERACTIVE" "$logfile" "${rebase_exit}"
  [[ ${rebase_rc} -eq ${CGW_RC_INDEX_LOCKED} ]] && _abort_on_lock_refusal "Interactive rebase"

  if [[ ${rebase_exit} -ne 0 ]]; then
    _abort_if_rebase_not_started
    echo "" | tee -a "$logfile"
    err_tee "[FAIL] INTERACTIVE REBASE HIT CONFLICTS"
    echo "" | tee -a "$logfile"
    cgw_classify_conflicts || true
    cgw_print_conflict_summary
    echo ""
    echo "  Resolve conflicts, then:"
    echo "    git add <resolved-files>"
    echo "    ./scripts/git/rebase_safe.sh --continue"
    echo ""
    echo "  To abort and restore:"
    echo "    ./scripts/git/rebase_safe.sh --abort"
    echo ""
    _note_stash_kept
    echo "Full log: $logfile"
    exit 1
  fi

  # An edit or break step in the todo list stops the rebase with exit 0: it is
  # paused, not complete, so the auto-stash must wait.
  if cgw_rebase_in_progress; then
    echo "" | tee -a "$logfile"
    echo "[!] INTERACTIVE REBASE PAUSED (an edit/break step in the todo list)" | tee -a "$logfile"
    echo "  Make your changes, then:"
    echo "    ./scripts/git/rebase_safe.sh --continue"
    echo ""
    echo "  To abort and restore:"
    echo "    ./scripts/git/rebase_safe.sh --abort"
    echo ""
    _note_stash_kept
    echo "Full log: $logfile"
    exit 0
  fi

  _restore_stash_if_needed

  echo "" | tee -a "$logfile"
  echo "[OK] SQUASH COMPLETE" | tee -a "$logfile"
  echo "  $(git log -1 --oneline)" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  if [[ "${pushed_count}" -gt 0 ]]; then
    echo "  [!] Your branch was previously pushed -- force-push required:"
    echo "    ./scripts/git/push_validated.sh --force"
    echo ""
  fi

  echo "Full log: $logfile"
}

# ---------------------------------------------------------------------------
# _cmd_abort — abort an in-progress rebase and restore the pre-rebase state.
# Globals:   logfile, _rebase_stash_created (read)
# Arguments: none
# Returns:   exits 0 on success, 1 on failure
# ---------------------------------------------------------------------------
_cmd_abort() {
  echo "=== Abort Rebase ===" | tee -a "$logfile"
  echo ""

  if ! cgw_rebase_in_progress; then
    echo "  No rebase in progress."
    exit 0
  fi

  echo "  Aborting rebase..." | tee -a "$logfile"
  if git rebase --abort 2>&1 | tee -a "$logfile"; then
    echo ""
    echo "[OK] Rebase aborted -- returned to: $(git branch --show-current 2>/dev/null || echo 'previous state')"
    if [[ ${_rebase_stash_created} -eq 1 ]]; then
      echo ""
      echo "  Your auto-stash is still saved. To restore:"
      echo "    git stash pop"
    fi
  else
    err "rebase --abort failed -- run 'git rebase --abort' manually"
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# _cmd_continue — continue a paused rebase after conflicts have been resolved.
# Globals:   logfile, CGW_CONFLICT_TOTAL (read via cgw_classify_conflicts)
# Arguments: none
# Returns:   exits 0 on success, 1 on failure
# ---------------------------------------------------------------------------
_cmd_continue() {
  echo "=== Continue Rebase ===" | tee -a "$logfile"
  echo ""

  if ! cgw_rebase_in_progress; then
    echo "  No rebase in progress."
    exit 0
  fi

  # Check for unresolved conflicts
  cgw_classify_conflicts || true
  if [[ "${CGW_CONFLICT_TOTAL}" -gt 0 ]]; then
    err "Unresolved conflicts still present -- resolve and 'git add' them first:"
    cgw_print_conflict_summary
    exit 1
  fi

  echo "  Continuing rebase..." | tee -a "$logfile"
  local cont_rc=0
  GIT_EDITOR=true cgw_run_with_lock_retry git rebase --continue 2>&1 | tee -a "$logfile"
  cont_rc=${PIPESTATUS[0]}
  if [[ ${cont_rc} -eq ${CGW_RC_INDEX_LOCKED} ]]; then
    err_tee "[FAIL] rebase --continue not attempted: index.lock refused (see [cgw-lock] message above)"
    echo "  Rebase is still paused -- re-run --continue once the lock clears."
    exit 1
  elif [[ ${cont_rc} -eq 0 ]]; then
    echo ""
    echo "[OK] Rebase continued"
    # Check if rebase is now complete
    if ! cgw_rebase_in_progress; then
      echo "  Rebase complete!"
      _restore_stash_if_needed
    else
      echo "  More conflicts to resolve -- fix them, then run --continue again."
    fi
  else
    err "rebase --continue failed -- check for remaining conflicts"
    echo ""
    cgw_classify_conflicts || true
    cgw_print_conflict_summary
    echo ""
    echo "  To abort: ./scripts/git/rebase_safe.sh --abort"
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# _cmd_skip — skip the current conflicting commit and resume the rebase.
# Globals:   logfile
# Arguments: none
# Returns:   exits 0 on success, 1 on failure
# ---------------------------------------------------------------------------
_cmd_skip() {
  echo "=== Skip Rebase Commit ===" | tee -a "$logfile"
  echo ""

  if ! cgw_rebase_in_progress; then
    echo "  No rebase in progress."
    exit 0
  fi

  echo "  [!] Skipping current commit -- its changes will be dropped."
  echo "  Current patch:"
  git log ORIG_HEAD -1 --oneline 2>/dev/null | while IFS= read -r line; do printf '    %s\n' "${line}"; done || true
  echo ""

  local skip_rc=0
  cgw_run_with_lock_retry git rebase --skip 2>&1 | tee -a "$logfile"
  skip_rc=${PIPESTATUS[0]}
  if [[ ${skip_rc} -eq ${CGW_RC_INDEX_LOCKED} ]]; then
    err_tee "[FAIL] rebase --skip not attempted: index.lock refused (see [cgw-lock] message above)"
    echo "  Rebase is still paused -- re-run --skip once the lock clears."
    exit 1
  elif [[ ${skip_rc} -eq 0 ]]; then
    echo ""
    echo "[OK] Commit skipped"
    if ! cgw_rebase_in_progress; then
      echo "  Rebase complete!"
      _restore_stash_if_needed
    fi
  else
    err "rebase --skip failed"
    exit 1
  fi
}

main "$@"
