#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# sync_branches.sh - Sync local branches with remote via fetch + pull
# Purpose: Keep branches up-to-date with origin. Protected branches
#          (CGW_PROTECTED_BRANCHES, default: target) are fast-forwarded only; others are
#          rebased with --rebase=merges so local merge commits survive.
# Usage: ./scripts/git/sync_branches.sh [OPTIONS]
#
# Globals:
#   SCRIPT_DIR          - Directory containing this script
#   PROJECT_ROOT        - Auto-detected git repo root (set by _config.sh)
#   logfile             - Set by init_logging
#   CGW_SOURCE_BRANCH   - Source branch name (default: development)
#   CGW_TARGET_BRANCH   - Target branch name (default: main)
# Arguments:
#   --all               Sync both source and target branches (default: current only)
#   --branch <name>     Sync a specific named branch (overrides --all)
#   --dry-run           Show what would be synced without making changes
#   --prune             Pass --prune to git fetch (remove stale remote-tracking refs)
#   --non-interactive   Skip prompts
#   -h, --help          Show help
# Returns:
#   0 on successful sync (also a dry run, or a declined stash prompt), 1 on a failed fetch or
#   branch sync, or when the auto-stashed changes did not restore cleanly (the stash is kept)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_branch_is_protected cgw_is_tree_clean cgw_net_git cgw_require_clean_tree cgw_rev_count
  cgw_set_non_interactive cgw_stopped_on_conflicts)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match sync_branches.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done

init_logging "sync_branches"
ensure_no_stale_index_lock || exit 1

# ============================================================================
# CLEANUP TRAP
# ============================================================================

_sync_original_branch=""
_sync_did_checkout=0
_sync_tree_was_stashed=0
_sync_dry_run=0
_SYNC_PROTECTED_FILES=()
_sync_current_old_head=""

_cleanup_sync() {
  local current
  current=$(git branch --show-current 2>/dev/null || true)
  if [[ ${#_SYNC_PROTECTED_FILES[@]} -gt 0 ]]; then
    echo "" >&2
    echo "[!] Interrupted mid-sync -- restoring protected skip-worktree files" >&2
    _sync_restore_skip_worktree "${_sync_current_old_head:-HEAD}" >&2 2>&1 || true
  fi
  git rebase --abort 2>/dev/null || true
  if [[ ${_sync_did_checkout} -eq 1 ]] && [[ -n "${_sync_original_branch}" ]] &&
    [[ "${current}" != "${_sync_original_branch}" ]]; then
    echo "" >&2
    echo "[!] Interrupted -- returning to: ${_sync_original_branch}" >&2
    git checkout "${_sync_original_branch}" 2>/dev/null || true
  fi
  if [[ ${_sync_tree_was_stashed:-0} -eq 1 ]]; then
    echo "" >&2
    echo "[!] Restoring auto-stashed changes..." >&2
    git stash pop >&2 2>&1 || true
    _sync_tree_was_stashed=0
  fi
}
trap _cleanup_sync EXIT INT TERM

# ============================================================================
# SKIP-WORKTREE PROTECTION (defense-in-depth for any skip-worktree file)
# ============================================================================
# git's skip-worktree bit hides local disk edits from `git status`/`diff-index`
# (and even from `git diff`, since git trusts the index instead of stat-ing the
# worktree once the bit is set), but it does NOT stop `git pull --rebase` from
# refusing when the incoming commit also touches that file ("local changes
# would be overwritten by merge"). Previously this meant a diverged
# skip-worktree file could abort an entire sync with no warning ([1/4] reported
# "clean"), requiring a manual clear-bit/stash/pull/restore/re-set-bit dance.
# These helpers do that dance automatically: protect (before the pull) backs up
# and resets any diverged skip-worktree file to HEAD so the pull can proceed;
# restore (after the pull) puts the local bytes back, re-applies the bit, and
# reports whatever upstream changed so the user can reconcile new fields.

# _sync_report_skip_worktree_divergence - informational-only scan used by the
# [1/4] working-tree check. Does not back up or mutate anything (aside from a
# transient, always-restored skip-worktree toggle needed to see real content).
_sync_report_skip_worktree_divergence() {
  local sw_files f
  local -a diverged=()
  sw_files=$(git ls-files -v | sed -n 's/^S //p')
  [[ -z "${sw_files}" ]] && return 0

  while IFS= read -r f; do
    [[ -z "${f}" ]] && continue
    git update-index --no-skip-worktree -- "${f}" || continue
    if ! git diff --quiet HEAD -- "${f}" 2>/dev/null; then
      diverged+=("${f}")
    fi
    git update-index --skip-worktree -- "${f}" ||
      err_tee "  [FAIL] Could not re-set skip-worktree on ${f}: git update-index --skip-worktree -- ${f}"
  done <<<"${sw_files}"

  if [[ ${#diverged[@]} -gt 0 ]]; then
    echo "[!] skip-worktree file(s) diverged from HEAD on disk (will be auto-protected during pull):" | tee -a "$logfile"
    printf '    %s\n' "${diverged[@]}" | tee -a "$logfile"
  fi
}

# _sync_protect_skip_worktree - call immediately before the pull. For each
# skip-worktree file that has genuinely diverged from HEAD on disk: back it up,
# reset it to HEAD (unblocking the pull), and record it in
# _SYNC_PROTECTED_FILES for _sync_restore_skip_worktree to fix up afterward.
# Files that have NOT diverged are left alone (bit re-set immediately). No-op
# when there are no skip-worktree files at all (the common case).
_sync_protect_skip_worktree() {
  _SYNC_PROTECTED_FILES=()
  local sw_files f
  sw_files=$(git ls-files -v | sed -n 's/^S //p')
  [[ -z "${sw_files}" ]] && return 0

  while IFS= read -r f; do
    [[ -z "${f}" ]] && continue
    git update-index --no-skip-worktree -- "${f}" || continue
    if ! git diff --quiet HEAD -- "${f}" 2>/dev/null; then
      echo "  [!] Protecting diverged skip-worktree file for pull: ${f}" | tee -a "$logfile"
      # Never reset the file unless its local bytes are safely backed up first.
      if ! cp -- "${f}" "${f}.cgw-bak"; then
        err_tee "  [FAIL] Cannot back up ${f} -- leaving it untouched (the pull may refuse)"
        git update-index --skip-worktree -- "${f}"
        continue
      fi
      if git checkout HEAD -- "${f}"; then
        _SYNC_PROTECTED_FILES+=("${f}")
      else
        err_tee "  [FAIL] Could not reset ${f} to HEAD -- local copy kept at ${f}.cgw-bak"
        git update-index --skip-worktree -- "${f}"
      fi
    else
      git update-index --skip-worktree -- "${f}"
    fi
  done <<<"${sw_files}"
}

# _sync_restore_skip_worktree - call after the pull (success, failure, or
# interruption -- always). Restores local bytes from the backup, re-applies
# skip-worktree, and reports the upstream diff (against the pre-pull HEAD
# passed as $1) so the user can reconcile any new shared fields. Never
# silently discards a protected file's local content.
# Arguments:
#   $1 - pre-pull HEAD (from `git rev-parse HEAD`, captured before protecting)
_sync_restore_skip_worktree() {
  local old_head="${1:-HEAD}"
  [[ ${#_SYNC_PROTECTED_FILES[@]} -eq 0 ]] && return 0

  local f upstream_diff
  for f in "${_SYNC_PROTECTED_FILES[@]}"; do
    echo "" | tee -a "$logfile"
    echo "  [*] Restoring protected file: ${f}" | tee -a "$logfile"
    upstream_diff=$(git diff "${old_head}" HEAD -- "${f}" 2>/dev/null || true)
    if [[ -n "${upstream_diff}" ]]; then
      echo "  Upstream changed this file during sync -- reconcile manually:" | tee -a "$logfile"
      echo "${upstream_diff}" | tee -a "$logfile"
    else
      echo "  Upstream did not change this file -- nothing to reconcile" | tee -a "$logfile"
    fi
    if [[ -f "${f}.cgw-bak" ]]; then
      if cp -- "${f}.cgw-bak" "${f}"; then
        rm -f -- "${f}.cgw-bak"
      else
        err_tee "  [FAIL] Could not restore ${f} -- your local copy is kept at ${f}.cgw-bak"
      fi
    fi
    git update-index --skip-worktree -- "${f}"
  done
  _SYNC_PROTECTED_FILES=()
  echo "" | tee -a "$logfile"
}

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

# sync_one_branch - Pull a single branch from origin (ff-only if protected, else rebase-merges).
# Arguments:
#   $1 - branch name
# Returns: 0 on success, 1 on failure
sync_one_branch() {
  local branch="$1"
  local current_branch
  current_branch=$(git branch --show-current)

  echo "" | tee -a "$logfile"
  echo "--- Syncing ${branch} ---" | tee -a "$logfile"

  if ! git show-ref --verify --quiet "refs/heads/${branch}"; then
    echo "  [!] Branch '${branch}' does not exist locally -- skipping" | tee -a "$logfile"
    return 0
  fi

  if ! git show-ref --verify --quiet "refs/remotes/${CGW_REMOTE}/${branch}"; then
    echo "  [!] No remote tracking branch '${CGW_REMOTE}/${branch}' -- skipping" | tee -a "$logfile"
    return 0
  fi

  # Protected branches (e.g. main) carry local --no-ff merge commits that a plain rebase
  # would flatten, so they only ever fast-forward. Everything else rebases, preserving
  # local merges (--rebase=merges).
  local protected=0
  cgw_branch_is_protected "${branch}" --policy push && protected=1

  local behind ahead
  behind=$(cgw_rev_count "HEAD" "${CGW_REMOTE}/${branch}" || echo "0")
  ahead=$(cgw_rev_count "${CGW_REMOTE}/${branch}" "HEAD" || echo "0")

  # In dry-run mode, report status and skip the actual sync
  if [[ ${_sync_dry_run} -eq 1 ]]; then
    if [[ "${current_branch}" != "${branch}" ]]; then
      # Use remote ref directly for accurate counts when not on this branch
      local remote_behind remote_ahead
      remote_behind=$(cgw_rev_count "refs/heads/${branch}" "${CGW_REMOTE}/${branch}" || echo "0")
      remote_ahead=$(cgw_rev_count "${CGW_REMOTE}/${branch}" "refs/heads/${branch}" || echo "0")
      behind="${remote_behind}"
      ahead="${remote_ahead}"
    fi
    echo "  Local: ${ahead} ahead, ${behind} behind ${CGW_REMOTE}/${branch}" | tee -a "$logfile"
    if [[ "${behind}" -eq 0 ]]; then
      echo "  [OK] Already up-to-date with ${CGW_REMOTE}/${branch}" | tee -a "$logfile"
    elif [[ ${protected} -eq 1 && "${ahead}" -gt 0 ]]; then
      echo "  Would REFUSE: ${branch} is protected and has diverged (fast-forward only)" | tee -a "$logfile"
    elif [[ ${protected} -eq 1 ]]; then
      echo "  Would pull --ff-only to sync ${behind} commit(s)" | tee -a "$logfile"
    else
      echo "  Would pull --rebase=merges to sync ${behind} commit(s)" | tee -a "$logfile"
    fi
    return 0
  fi

  if [[ "${current_branch}" != "${branch}" ]]; then
    if ! git checkout "${branch}" >>"$logfile" 2>&1; then
      err_tee "  [FAIL] Failed to checkout ${branch}"
      return 1
    fi
    echo "  Switched to ${branch}" | tee -a "$logfile"
    _sync_did_checkout=1
    # Recompute ahead/behind from this branch's perspective
    behind=$(cgw_rev_count "HEAD" "${CGW_REMOTE}/${branch}" || echo "0")
    ahead=$(cgw_rev_count "${CGW_REMOTE}/${branch}" "HEAD" || echo "0")
  fi

  echo "  Local: ${ahead} ahead, ${behind} behind ${CGW_REMOTE}/${branch}" | tee -a "$logfile"

  if [[ "${behind}" -eq 0 ]]; then
    echo "  [OK] Already up-to-date with ${CGW_REMOTE}/${branch}" | tee -a "$logfile"
    return 0
  fi

  local pull_mode="--rebase=merges"
  if [[ ${protected} -eq 1 ]]; then
    pull_mode="--ff-only"
    if [[ "${ahead}" -gt 0 ]]; then
      err_tee "  [FAIL] ${branch} is protected and has diverged: ${ahead} local commit(s) vs ${behind} on ${CGW_REMOTE}/${branch}"
      echo "  A protected branch is only fast-forwarded (a rebase would flatten local merge commits)." | tee -a "$logfile"
      echo "  Reconcile explicitly, then re-run:" | tee -a "$logfile"
      echo "    1. Merge the remote in:           git pull --no-rebase ${CGW_REMOTE} ${branch}" | tee -a "$logfile"
      echo "    2. Or discard the local commits:  tag a backup, then git reset --hard ${CGW_REMOTE}/${branch}" | tee -a "$logfile"
      return 1
    fi
  elif [[ "${ahead}" -gt 0 ]]; then
    echo "  [!] Diverged: ${ahead} local commits will be rebased on top of ${behind} remote commits (local merges preserved)" | tee -a "$logfile"
  fi

  _sync_current_old_head=$(git rev-parse HEAD)
  _sync_protect_skip_worktree

  local pull_args=(pull "${pull_mode}" "${CGW_REMOTE}" "${branch}")
  if run_git_with_logging "GIT PULL ${branch}" "$logfile" "${pull_args[@]}"; then
    echo "  [OK] ${branch} synced successfully" | tee -a "$logfile"
    _sync_restore_skip_worktree "${_sync_current_old_head}"
    return 0
  else
    err_tee "  [FAIL] Pull (${pull_mode}) failed for ${branch}"
    if [[ "${pull_mode}" != "--ff-only" ]]; then
      echo "  Aborting rebase..." | tee -a "$logfile"
      git rebase --abort 2>/dev/null || true
    fi
    _sync_restore_skip_worktree "${_sync_current_old_head}"
    echo "  Manual action needed: git pull ${pull_mode} ${CGW_REMOTE} ${branch}" | tee -a "$logfile"
    return 1
  fi
}

# ============================================================================
# MAIN
# ============================================================================

main() {
  local sync_all=0
  local sync_branch=""
  local dry_run=0
  local prune=0

  while [[ $# -gt 0 ]]; do
    case "${1}" in
      --help | -h)
        echo "Usage: ./scripts/git/sync_branches.sh [OPTIONS]"
        echo ""
        echo "Sync local branches with remote (CGW_REMOTE) via fetch + pull."
        echo ""
        echo "Options:"
        echo "  --all               Sync both source and target branches (default: current only)"
        echo "  --branch <name>     Sync a specific named branch (overrides --all)"
        echo "  --dry-run           Show what would be synced without making changes"
        echo "  --prune             Remove stale remote-tracking refs during fetch"
        echo "  --non-interactive   Skip prompts (auto-stash uncommitted changes)"
        echo "  -y, --yes           Same as --non-interactive"
        echo "  -h, --help          Show this help"
        echo ""
        echo "Behavior:"
        echo "  - Runs git fetch ${CGW_REMOTE} first to update remote refs"
        echo "  - Protected branches (CGW_PROTECTED_BRANCHES, default: ${CGW_TARGET_BRANCH}): git pull --ff-only;"
        echo "    if diverged, refuses and prints reconcile options (never flattens local merges)"
        echo "  - Other branches: git pull --rebase=merges (linear history, local merges preserved)"
        echo "  - With --all: switches between branches, returns to starting branch"
        echo "  - With --branch: syncs only the named branch, returns to starting branch"
        echo "  - Warns if local diverges from remote before pulling"
        echo ""
        echo "Configuration:"
        echo "  CGW_SOURCE_BRANCH   Source branch (default: development)"
        echo "  CGW_TARGET_BRANCH   Target branch (default: main)"
        echo ""
        echo "Environment:"
        echo "  CGW_NON_INTERACTIVE=1   Same as --non-interactive"
        echo "  CGW_REMOTE              Remote name (default: origin)"
        echo ""
        echo "Exit codes:"
        echo "  0  Synced, a dry run, or the stash prompt was declined (nothing changed)"
        echo "  1  A fetch or branch sync failed, or the auto-stashed changes did not restore"
        echo "     cleanly: they conflict or git refused the pop. The stash is kept; see the log."
        exit 0
        ;;
      --all) sync_all=1 ;;
      --branch)
        sync_branch="${2:-}"
        shift
        ;;
      --dry-run) dry_run=1 ;;
      --prune) prune=1 ;;
      --non-interactive | --yes | -y)
        cgw_set_non_interactive
        ;;
      *)
        echo "[ERROR] Unknown flag: $1" >&2
        exit 1
        ;;
    esac
    shift
  done

  _sync_dry_run=${dry_run}

  {
    echo "========================================="
    echo "Sync Branches Log"
    echo "========================================="
    echo "Start Time: $(date)"
    echo "Working Directory: ${PROJECT_ROOT}"
  } >"$logfile"

  echo "=== Branch Sync ===" | tee -a "$logfile"
  echo "" | tee -a "$logfile"
  echo "Workflow Log: ${logfile}" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  if [[ ${dry_run} -eq 1 ]]; then
    echo "=== DRY RUN -- no changes will be made ===" | tee -a "$logfile"
    echo "" | tee -a "$logfile"
  fi

  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  _sync_original_branch=$(git branch --show-current)

  # [1/4] Check working tree
  echo "[1/4] Checking working tree..." | tee -a "$logfile"
  if cgw_is_tree_clean; then
    echo "[OK] Working tree clean" | tee -a "$logfile"
  elif [[ ${dry_run} -eq 1 ]]; then
    echo "[!] Uncommitted changes detected (dry run -- skipping auto-stash)" | tee -a "$logfile"
  else
    if ! cgw_require_clean_tree --on-dirty confirm-stash --reason "sync"; then
      exit 0
    fi
    [[ "${_CGW_TREE_WAS_STASHED:-0}" -eq 1 ]] && _sync_tree_was_stashed=1
  fi
  # diff-index above ignores skip-worktree files by design (that's the bug
  # class this hardening targets) -- surface real disk divergence separately
  # so it's never silently reported as "clean". Actual protect/restore happens
  # automatically per-branch in sync_one_branch; this is informational only.
  _sync_report_skip_worktree_divergence
  echo "" | tee -a "$logfile"

  # [2/4] Fetch from origin
  log_section_start "[2/4] GIT FETCH" "$logfile"
  local fetch_args=(fetch "${CGW_REMOTE}")
  [[ ${prune} -eq 1 ]] && fetch_args=(fetch "${CGW_REMOTE}" --prune)
  echo "Fetching from ${CGW_REMOTE}${prune:+ (--prune)}..." | tee -a "$logfile"
  if cgw_net_git "${fetch_args[@]}" >>"$logfile" 2>&1; then
    echo "[OK] Fetch complete" | tee -a "$logfile"
    log_section_end "[2/4] GIT FETCH" "$logfile" "0"
  else
    err_tee "[FAIL] Fetch failed -- check network/auth"
    log_section_end "[2/4] GIT FETCH" "$logfile" "1"
    exit 1
  fi
  echo "" | tee -a "$logfile"

  # [3/4] Sync branches
  log_section_start "[3/4] SYNC BRANCHES" "$logfile"

  local sync_failed=0

  if [[ -n "${sync_branch}" ]]; then
    sync_one_branch "${sync_branch}" || sync_failed=1
  elif [[ ${sync_all} -eq 1 ]]; then
    sync_one_branch "${CGW_SOURCE_BRANCH}" || sync_failed=1
    sync_one_branch "${CGW_TARGET_BRANCH}" || sync_failed=1
  else
    sync_one_branch "${_sync_original_branch}" || sync_failed=1
  fi

  log_section_end "[3/4] SYNC BRANCHES" "$logfile" "${sync_failed}"
  echo "" | tee -a "$logfile"

  # Return to original branch if we moved
  local current_after
  current_after=$(git branch --show-current)
  if [[ "${current_after}" != "${_sync_original_branch}" ]]; then
    git checkout "${_sync_original_branch}" >>"$logfile" 2>&1
    echo "Returned to: ${_sync_original_branch}" | tee -a "$logfile"
    echo "" | tee -a "$logfile"
  fi

  # Restore auto-stashed changes
  local restore_failed=0
  if [[ ${_sync_tree_was_stashed} -eq 1 ]]; then
    echo "Restoring auto-stashed changes..." | tee -a "$logfile"
    if git stash pop >>"$logfile" 2>&1; then
      echo "  [OK] Auto-stashed changes restored" | tee -a "$logfile"
    elif cgw_stopped_on_conflicts; then
      echo "  [!] Auto-stashed changes restored with conflicts (stash retained)" | tee -a "$logfile" >&2
      restore_failed=1
    else
      echo "  [!] Auto-stashed changes NOT restored: git refused the pop (stash retained, see log)" | tee -a "$logfile" >&2
      echo "      Restore them with: git stash pop" | tee -a "$logfile" >&2
      restore_failed=1
    fi
    _sync_tree_was_stashed=0
    echo "" | tee -a "$logfile"
  fi

  # [4/4] Summary
  {
    echo "========================================"
    echo "[4/4] SYNC SUMMARY"
    echo "========================================"
  } | tee -a "$logfile"

  if [[ ${dry_run} -eq 1 ]]; then
    echo "[OK] DRY RUN COMPLETE -- no changes made" | tee -a "$logfile"
  elif [[ ${sync_failed} -eq 0 ]]; then
    echo "[OK] SYNC SUCCESSFUL" | tee -a "$logfile"
  else
    echo "[!] SYNC COMPLETED WITH ERRORS" | tee -a "$logfile"
    echo "  Check log for details: ${logfile}" | tee -a "$logfile"
  fi
  # A sync that left the local changes half-restored is not done: the caller must look.
  if [[ ${restore_failed} -eq 1 ]]; then
    echo "[WARN] SYNC DONE -- LOCAL CHANGES NOT RESTORED CLEANLY" | tee -a "$logfile" >&2
    echo "  Resolve the conflicts, or run git stash pop; the stash is kept until then." | tee -a "$logfile" >&2
  fi

  {
    echo ""
    echo "End Time: $(date)"
  } | tee -a "$logfile"

  echo "Full log: $logfile"

  [[ ${restore_failed} -eq 1 ]] && return 1
  return ${sync_failed}
}

main "$@"
