#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# repo_health.sh - Repository health check and maintenance
# Purpose: Run integrity checks (git fsck), trigger garbage collection (git gc),
#          report repository size, detect large files, and check ref consistency.
#          Especially useful for TouchDesigner projects with large binary files.
# Usage: ./scripts/git/repo_health.sh [OPTIONS]
#
# Globals:
#   SCRIPT_DIR   - Directory containing this script
#   PROJECT_ROOT - Auto-detected git repo root (set by _config.sh)
# Arguments:
#   --gc         Run git gc (garbage collection) in addition to checks
#   --full       Run git fsck --full (slower but more thorough)
#   --large <N>  Report files larger than N MB (default: 10)
#   -h, --help   Show help
# Returns:
#   0 on healthy repo, 1 if issues found

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_crlf_in_index_files cgw_list_backup_tags cgw_rev_count)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match repo_health.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done

# human_size - Convert bytes to human-readable string (POSIX: uses awk, not bc)
human_size() {
  local bytes="$1"
  if ((bytes >= 1073741824)); then
    awk "BEGIN{printf \"%.1f GB\", ${bytes}/1073741824}"
  elif ((bytes >= 1048576)); then
    awk "BEGIN{printf \"%.1f MB\", ${bytes}/1048576}"
  elif ((bytes >= 1024)); then
    awk "BEGIN{printf \"%.1f KB\", ${bytes}/1024}"
  else
    printf "%d B" "${bytes}"
  fi
}

main() {
  local run_gc=0
  local full_fsck=0
  local large_threshold_mb=10

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help | -h)
        echo "Usage: ./scripts/git/repo_health.sh [OPTIONS]"
        echo ""
        echo "Check repository health, find large files, and optionally run maintenance."
        echo ""
        echo "Options:"
        echo "  --gc          Run git gc (garbage collection) -- removes unreachable objects"
        echo "  --full        Run git fsck --full (slower, more thorough)"
        echo "  --large <N>   Report files >N MB in git history (default: 10)"
        echo "  -h, --help    Show this help"
        echo ""
        echo "Checks performed:"
        echo "  1. Repository integrity (git fsck)"
        echo "  2. Object store size"
        echo "  3. Large files in git history"
        echo "  4. Stale backup tags count"
        echo "  5. Line-ending hygiene (CRLF retained in the index)"
        echo "  6. Branch divergence summary"
        echo "  7. Installed git hooks match .githooks/"
        echo ""
        echo "Environment:"
        echo "  CGW_REMOTE   Remote name for divergence check (default: origin)"
        exit 0
        ;;
      --gc) run_gc=1 ;;
      --full) full_fsck=1 ;;
      --large)
        large_threshold_mb="${2:-10}"
        shift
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

  local overall_ok=0

  echo "=== Repository Health Check ==="
  echo "Repository: ${PROJECT_ROOT}"
  echo "Date:       $(date)"
  echo ""

  # -- [1] Integrity check (git fsck) ---------------------------------------
  echo "--- [1/7] Integrity Check ---"
  local fsck_args=("--no-reflogs")
  [[ ${full_fsck} -eq 1 ]] && fsck_args=("--full")

  local fsck_output
  if fsck_output=$(git fsck "${fsck_args[@]}" 2>&1); then
    echo "  [OK] No integrity issues found"
  else
    echo "  [!] Integrity issues detected:"
    echo "${fsck_output}" | grep -v "^Checking" | head -20
    overall_ok=1
  fi
  echo ""

  # -- [2] Object store size -------------------------------------------------
  echo "--- [2/7] Object Store Size ---"
  # Use git count-objects (cross-platform, no GNU du needed)
  local obj_size_kb=0 pack_count=0
  while IFS=': ' read -r key val; do
    case "${key}" in
      size) obj_size_kb=$((obj_size_kb + val)) ;;
      size-pack) obj_size_kb=$((obj_size_kb + val)) ;;
      packs) pack_count="${val}" ;;
    esac
  done < <(git count-objects -v 2>/dev/null)
  local obj_size_bytes=$((obj_size_kb * 1024))
  echo "  Objects:  $(human_size "${obj_size_bytes}")"
  echo "  Packs:    ${pack_count}"

  if [[ ${pack_count} -gt 3 ]]; then
    echo "  [!] Many pack files (${pack_count}) -- consider running: git gc"
  fi

  # Worktree size -- use POSIX du -sk (1024-byte blocks), available everywhere
  local wt_size_kb
  wt_size_kb=$(du -sk . 2>/dev/null | cut -f1 || echo "0")
  local wt_size_bytes=$((wt_size_kb * 1024))
  echo "  Worktree: $(human_size "${wt_size_bytes}") (includes .git)"
  echo ""

  # -- [3] Large files in history --------------------------------------------
  echo "--- [3/7] Large Files in History (>${large_threshold_mb}MB) ---"
  local threshold_bytes=$((large_threshold_mb * 1048576))
  local large_count=0

  # Use git cat-file to find large blobs
  while IFS=' ' read -r size hash; do
    if [[ ${size} -gt ${threshold_bytes} ]]; then
      # Find the path for this blob
      local path
      path=$(git log --all --find-object="${hash}" --oneline --name-only 2>/dev/null | grep -v "^[0-9a-f]" | head -1 || echo "(unknown path)")
      printf "  %s  %s\n" "$(human_size "${size}")" "${path:-${hash}}"
      ((large_count++)) || true
    fi
  done < <(git cat-file --batch-check='%(objectsize) %(objectname)' --batch-all-objects 2>/dev/null | awk '$1 ~ /^[0-9]+$/')

  if [[ ${large_count} -eq 0 ]]; then
    echo "  [OK] No files exceed ${large_threshold_mb}MB threshold"
  else
    echo ""
    echo "  [!] ${large_count} large file(s) found in git history"
    echo "  Consider: git lfs track for future additions"
    overall_ok=1
  fi
  echo ""

  # -- [4] Backup tag count --------------------------------------------------
  echo "--- [4/7] Backup Tags ---"
  local backup_count
  backup_count=$(cgw_list_backup_tags 2>/dev/null | wc -l | tr -d ' ')
  echo "  Backup tags: ${backup_count}"

  if [[ ${backup_count} -gt 20 ]]; then
    echo "  [!] Many backup tags -- consider running:"
    echo "    ./scripts/git/branch_cleanup.sh --tags --execute"
  elif [[ ${backup_count} -gt 0 ]]; then
    echo "  Most recent: $(cgw_list_backup_tags | sort -r | head -1)"
  fi
  echo ""

  # -- [5] Line-ending hygiene -------------------------------------------------
  # Advisory only -- a CRLF-in-index file is legal git state and (after the
  # cgw_lint_files_diverging_from_index arbiter) no longer breaks the commit
  # gate. Surfaced here so users notice before it surprises them elsewhere.
  echo "--- [5/7] Line-Ending Hygiene ---"
  local -a crlf_files=()
  local crlf_f
  while IFS= read -r crlf_f; do
    [[ -n "${crlf_f}" ]] && crlf_files+=("${crlf_f}")
  done < <(cgw_crlf_in_index_files 2>/dev/null)

  if [[ ${#crlf_files[@]} -eq 0 ]]; then
    echo "  [OK] No CRLF-in-index files"
  else
    echo "  [!] ${#crlf_files[@]} file(s) hold CRLF in the index while filters normalize to LF:"
    for crlf_f in "${crlf_files[@]}"; do
      echo "        ${crlf_f}"
    done
    echo "  Fix with: git add --renormalize <file> && ./scripts/git/commit_enhanced.sh 'fix: renormalize line endings'"
  fi
  echo ""

  # -- [6] Branch summary ----------------------------------------------------
  echo "--- [6/7] Branch Status ---"
  local current_branch
  current_branch=$(git branch --show-current 2>/dev/null || echo "(detached)")
  echo "  Current:  ${current_branch}"

  for branch in "${CGW_SOURCE_BRANCH}" "${CGW_TARGET_BRANCH}"; do
    if git show-ref --verify --quiet "refs/heads/${branch}" 2>/dev/null; then
      local ahead behind
      if ahead=$(cgw_rev_count "${CGW_REMOTE}/${branch}" "${branch}") &&
        behind=$(cgw_rev_count "${branch}" "${CGW_REMOTE}/${branch}"); then
        echo "  ${branch}: ${ahead} ahead, ${behind} behind ${CGW_REMOTE}"
      else
        echo "  ${branch}: (no remote tracking branch)"
      fi
    fi
  done
  echo ""

  # -- [7] Installed hooks vs tracked .githooks/ ---------------------------------
  # Advisory only: git runs .git/hooks/<name>, so a pull or branch switch that changed the
  # tracked copy is invisible until install_hooks.sh is re-run.
  echo "--- [7/7] Installed Hooks ---"
  local hooks_dir hook_name stale_hooks=0
  hooks_dir="$(git rev-parse --git-common-dir 2>/dev/null)/hooks"
  for hook_name in pre-commit pre-push pre-rebase; do
    [[ -f ".githooks/${hook_name}" ]] || continue
    if [[ ! -f "${hooks_dir}/${hook_name}" ]]; then
      echo "  [!] ${hook_name}: tracked in .githooks/ but not installed"
      stale_hooks=$((stale_hooks + 1))
    elif ! cmp -s ".githooks/${hook_name}" "${hooks_dir}/${hook_name}"; then
      echo "  [!] ${hook_name}: installed hook differs from .githooks/${hook_name}"
      stale_hooks=$((stale_hooks + 1))
    fi
  done
  if [[ ${stale_hooks} -eq 0 ]]; then
    echo "  [OK] Installed hooks match .githooks/"
  else
    echo "  Fix with: ./scripts/git/install_hooks.sh"
  fi
  echo ""

  # -- Garbage collection (optional) ----------------------------------------
  if [[ ${run_gc} -eq 1 ]]; then
    echo "--- Garbage Collection ---"
    echo "Running git gc --auto..."
    if git gc --auto 2>&1 | grep -v "^Auto packing\|^Counting\|^Delta\|^Compressing\|^Writing\|^Total" | head -10; then
      echo "  [OK] Garbage collection complete"
    else
      echo "  [OK] Nothing to collect"
    fi
    echo ""
  fi

  # -- Summary ---------------------------------------------------------------
  echo "=== Summary ==="
  if [[ ${overall_ok} -eq 0 ]]; then
    echo "[OK] Repository is healthy"
  else
    echo "[!] Issues found -- review output above"
    echo ""
    echo "Common fixes:"
    echo "  Integrity issues:  git fsck --full"
    echo "  Pack files:        git gc"
    echo "  Large files:       git lfs track '*.ext'"
  fi

  return ${overall_ok}
}

main "$@"
