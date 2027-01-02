#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# branch_cleanup.sh - Prune stale local and remote branches
# Purpose: Delete local branches already merged into the target branch,
#          prune stale remote-tracking refs, and optionally clean up old
#          backup tags. Safe by default (--dry-run). See Pro Git Ch3 p.85-87.
# Usage: ./scripts/git/branch_cleanup.sh [OPTIONS]
#
# Always protected (regardless of CGW_TARGET_BRANCH): main, master,
# development, develop, the repo's ${CGW_REMOTE}/HEAD default branch (see cgw_default_branch in
# _common.sh), CGW_TARGET_BRANCH, CGW_SOURCE_BRANCH, CGW_PROTECTED_BRANCHES,
# the current branch, and any branch checked out in another worktree.
# CGW_TARGET_BRANCH can be overridden per invocation (e.g. to merge into
# development); without the always-protected set, the repo's actual stable
# branch would then look "merged" and get deleted.
#
# Globals:
#   SCRIPT_DIR             - Directory containing this script
#   PROJECT_ROOT           - Auto-detected git repo root (set by _config.sh)
#   CGW_TARGET_BRANCH      - Branch used as merge base (default: main)
#   CGW_PROTECTED_BRANCHES - Branches never deleted (default: $CGW_TARGET_BRANCH)
#   CGW_SOURCE_BRANCH      - Source branch (also protected by default)
# Arguments:
#   --dry-run          Preview changes without deleting anything (default)
#   --execute          Actually delete (merged branches; refs/tags only with --remote/--tags)
#   --branch <name>    Of the merged local branches, take only this one (default: all)
#   --remote           Also prune stale remote-tracking refs (git remote prune)
#   --tags             Also clean up old CGW backup tags (all pre-<op>-* families; see CGW_BACKUP_OPS in _common.sh)
#   --older-than <N>   With --tags: only delete backup tags older than N days (default: 30)
#   --non-interactive  Skip confirmation prompts
#   -h, --help         Show help
# Returns:
#   0 on success, 1 on failure (also when a merged branch could not be deleted, or
#   with --branch when the target branch does not exist here)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_branch_is_protected cgw_confirm cgw_list_backup_tags cgw_net_git
  cgw_set_non_interactive)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match branch_cleanup.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done
ensure_no_stale_index_lock || exit 1

main() {
  local execute=0
  local prune_remote=0
  local clean_tags=0
  local older_than_days=30
  local only_branch=""
  local failed=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help | -h)
        echo "Usage: ./scripts/git/branch_cleanup.sh [OPTIONS]"
        echo ""
        echo "Clean up merged local branches, stale remote-tracking refs, and backup tags."
        echo "Defaults to dry-run (preview only). Pass --execute to actually delete."
        echo ""
        echo "Options:"
        echo "  --dry-run          Preview only -- explicit form of the default"
        echo "  --execute          Delete merged branches (without this, only previews)"
        echo "  --branch <name>    Of the merged local branches, take only this one (default: all)"
        echo "  --remote           Prune stale remote-tracking refs (git remote prune \${CGW_REMOTE})"
        echo "  --tags             Clean up old CGW backup tags (all pre-<op>-* families; see CGW_BACKUP_OPS in _common.sh)"
        echo "  --older-than <N>   With --tags: only delete backup tags older than N days (default: 30)"
        echo "  --non-interactive  Skip confirmation prompts"
        echo "  -h, --help         Show this help"
        echo ""
        echo "Protected branches (never deleted):"
        echo "  ${CGW_TARGET_BRANCH}, ${CGW_SOURCE_BRANCH}"
        echo "  Plus: CGW_PROTECTED_BRANCHES setting"
        echo "  Always: main, master, development, develop, \${CGW_REMOTE}/HEAD default branch,"
        echo "          current branch, branches checked out in other worktrees"
        echo ""
        echo "Environment:"
        echo "  CGW_REMOTE   Remote name (default: origin)"
        echo ""
        echo "Examples:"
        echo "  ./scripts/git/branch_cleanup.sh                    # dry-run preview"
        echo "  ./scripts/git/branch_cleanup.sh --execute          # delete merged branches"
        echo "  ./scripts/git/branch_cleanup.sh --branch feat/x --execute  # delete only feat/x, if merged"
        echo "  ./scripts/git/branch_cleanup.sh --execute --remote # also prune remote refs"
        echo "  ./scripts/git/branch_cleanup.sh --execute --tags --older-than 14"
        exit 0
        ;;
      --dry-run) execute=0 ;;
      --execute) execute=1 ;;
      --branch)
        only_branch="${2:-}"
        if [[ -z "${only_branch}" || "${only_branch}" == -* ]]; then
          err "--branch requires a branch name"
          exit 1
        fi
        shift
        ;;
      --remote) prune_remote=1 ;;
      --tags) clean_tags=1 ;;
      --older-than)
        older_than_days="${2:-30}"
        shift
        ;;
      --non-interactive)
        cgw_set_non_interactive
        ;;
      *)
        echo "[ERROR] Unknown flag: $1" >&2
        exit 1
        ;;
    esac
    shift
  done

  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  local mode_label="DRY RUN"
  [[ ${execute} -eq 1 ]] && mode_label="EXECUTE"

  echo "=== Branch Cleanup [${mode_label}] ==="
  echo ""
  [[ ${execute} -eq 0 ]] && echo "  (dry run -- pass --execute to actually delete)" && echo ""

  local current_branch
  current_branch=$(git branch --show-current 2>/dev/null || echo "")

  # Also protect any branch checked out in another worktree -- deleting it
  # would fail loudly there, but it's still not this script's call to make.
  local -a wt_branches=()
  while IFS= read -r _wt_branch; do
    [[ -n "${_wt_branch}" ]] && wt_branches+=("${_wt_branch#refs/heads/}")
  done < <(git worktree list --porcelain 2>/dev/null | grep '^branch ' | cut -d' ' -f2-)

  # -- [1] Merged local branches ---------------------------------------------
  echo "--- [1] Merged Local Branches (merged into ${CGW_TARGET_BRANCH}) ---"

  # The full name: git reads a bare one as the tag, when there is a tag of that name.
  local target_ref="refs/heads/${CGW_TARGET_BRANCH}"
  git show-ref --verify --quiet "${target_ref}" || target_ref="${CGW_TARGET_BRANCH}"
  if [[ -n "${only_branch}" ]] && ! git rev-parse --verify --quiet "${target_ref}^{commit}" >/dev/null; then
    err "The target branch ${CGW_TARGET_BRANCH} (CGW_TARGET_BRANCH) does not exist here: cannot tell what is merged"
    exit 1
  fi

  local -a merged_branches=()
  while IFS= read -r branch; do
    # Skip empty
    [[ -z "${branch}" ]] && continue
    [[ -n "${only_branch}" && "${branch}" != "${only_branch}" ]] && continue

    # Skip protected branches (main, master, source, target, default, and CGW_PROTECTED_BRANCHES)
    cgw_branch_is_protected "${branch}" --policy cleanup && continue

    # Skip branches checked out in other worktrees
    local in_wt=0
    for wb in "${wt_branches[@]+"${wt_branches[@]}"}"; do
      [[ "${branch}" == "${wb}" ]] && in_wt=1 && break
    done
    [[ ${in_wt} -eq 1 ]] && continue

    # Skip current branch
    [[ "${branch}" == "${current_branch}" ]] && continue

    merged_branches+=("${branch}")
  done < <(git for-each-ref --format='%(refname:lstrip=2)' refs/heads --merged="${target_ref}" 2>/dev/null)

  if [[ ${#merged_branches[@]} -eq 0 && -n "${only_branch}" ]]; then
    echo "  [OK] Nothing to delete: ${only_branch} is not a merged local branch, or it is protected or checked out"
  elif [[ ${#merged_branches[@]} -eq 0 ]]; then
    echo "  [OK] No merged local branches to clean up"
  else
    echo "  Branches merged into ${CGW_TARGET_BRANCH}:"
    for branch in "${merged_branches[@]}"; do
      local last_commit
      last_commit=$(git log -1 --format="%h %s (%ar)" "refs/heads/${branch}" 2>/dev/null || echo "(unknown)")
      echo "    ${branch}  -- ${last_commit}"
    done
    echo ""

    if [[ ${execute} -eq 1 ]]; then
      if cgw_confirm "Delete ${#merged_branches[@]} merged branch(es)?" --non-interactive accept; then
        _delete_local_branches "${target_ref}" "${merged_branches[@]}" || failed=1
      else
        echo "  Skipped local branch deletion"
      fi
    else
      echo "  Would delete: ${#merged_branches[@]} branch(es)"
    fi
  fi
  echo ""

  # -- [2] Remote-tracking refs ----------------------------------------------
  if [[ ${prune_remote} -eq 1 ]]; then
    echo "--- [2] Stale Remote-Tracking Refs ---"

    if [[ ${execute} -eq 1 ]]; then
      echo "  Pruning stale refs from ${CGW_REMOTE}..."
      local prune_out prune_rc=0
      prune_out="$(cgw_net_git remote prune "${CGW_REMOTE}" 2>&1)" || prune_rc=$?
      if [[ ${prune_rc} -eq 124 ]]; then
        echo "${prune_out}" >&2 # the timeout error; the grep below would swallow it
      elif grep -E "pruned|\\[pruned\\]" <<<"${prune_out}" | sed 's/^/  /'; then
        : # output shown inline
      else
        echo "  [OK] No stale remote-tracking refs"
      fi
    else
      # Dry-run: show what would be pruned
      local stale_count=0 dry_out dry_rc=0
      dry_out="$(cgw_net_git remote prune --dry-run "${CGW_REMOTE}" 2>&1)" || dry_rc=$?
      if [[ ${dry_rc} -eq 124 ]]; then
        echo "${dry_out}" >&2 # the timeout error; the grep below would swallow it
      fi
      while IFS= read -r ref; do
        echo "  Would prune: ${ref}"
        ((stale_count++)) || true
      done < <(grep "\\[would prune\\]" <<<"${dry_out}" | awk '{print $NF}')
      [[ ${stale_count} -eq 0 && ${dry_rc} -ne 124 ]] && echo "  [OK] No stale remote-tracking refs"
    fi
    echo ""
  fi

  # -- [3] Backup tags -------------------------------------------------------
  if [[ ${clean_tags} -eq 1 ]]; then
    echo "--- [3] Old Backup Tags (older than ${older_than_days} days) ---"

    local cutoff_epoch
    # POSIX-compatible date arithmetic: go back N days in seconds
    cutoff_epoch=$(date +%s)
    cutoff_epoch=$((cutoff_epoch - older_than_days * 86400))

    local -a old_tags=()
    while IFS= read -r tag; do
      local tag_epoch
      tag_epoch=$(git log -1 --format="%ct" "${tag}" 2>/dev/null || echo "0")
      if [[ ${tag_epoch} -le ${cutoff_epoch} ]]; then
        old_tags+=("${tag}")
      fi
    done < <(cgw_list_backup_tags 2>/dev/null | sort)

    if [[ ${#old_tags[@]} -eq 0 ]]; then
      echo "  [OK] No backup tags older than ${older_than_days} days"
    else
      echo "  Old backup tags:"
      local total_all
      total_all=$(cgw_list_backup_tags 2>/dev/null | wc -l | tr -d ' ')
      for tag in "${old_tags[@]}"; do
        local tag_date
        tag_date=$(git log -1 --format="%ar" "${tag}" 2>/dev/null || echo "unknown")
        echo "    ${tag}  (${tag_date})"
      done
      echo ""
      echo "  (${#old_tags[@]} old / ${total_all} total backup tags)"

      if [[ ${execute} -eq 1 ]]; then
        if cgw_confirm "Delete ${#old_tags[@]} old backup tag(s)?" --non-interactive accept; then
          _delete_tags "${old_tags[@]}"
        else
          echo "  Skipped backup tag deletion"
        fi
      else
        echo "  Would delete: ${#old_tags[@]} backup tag(s)"
      fi
    fi
    echo ""
  fi

  echo "=== Done ==="
  if [[ ${execute} -eq 0 ]]; then
    echo "Run with --execute to apply changes."
  fi
  return "${failed}"
}

# _delete_local_branches <target ref> <branch>... -- returns 1 when one is left
_delete_local_branches() {
  local target_ref="$1" deleted=0 failed=0 out
  shift
  for branch in "$@"; do
    # Not -d: it compares with the upstream or the current branch, and refuses a branch that is
    # merged into the target only. The ancestry check is the proof for -D.
    if ! git merge-base --is-ancestor "refs/heads/${branch}" "${target_ref}"; then
      echo "  [FAIL] Kept: ${branch} (not merged into ${CGW_TARGET_BRANCH})" >&2
      ((failed++)) || true
    elif out=$(git branch -D "${branch}" 2>&1); then
      echo "  [OK] Deleted: ${branch}"
      ((deleted++)) || true
    else
      echo "  [FAIL] Failed: ${branch} (${out//$'\n'/ })" >&2
      ((failed++)) || true
    fi
  done
  echo "  Deleted: ${deleted}, Failed: ${failed}"
  [[ ${failed} -eq 0 ]]
}

_delete_tags() {
  local deleted=0
  for tag in "$@"; do
    if git tag -d "${tag}" 2>/dev/null; then
      echo "  [OK] Deleted: ${tag}"
      ((deleted++)) || true
    else
      echo "  [FAIL] Failed to delete: ${tag}" >&2
    fi
  done
  echo "  Deleted: ${deleted} tag(s)"
}

main "$@"
