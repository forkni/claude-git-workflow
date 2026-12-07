#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# stash_work.sh - Safe stash wrapper with logging and untracked file support
# Purpose: Wrapper around git stash that always includes untracked files (-u),
#          supports named stashes, and logs operations for traceability.
# Usage: ./scripts/git/stash_work.sh <command> [OPTIONS]
#
# Commands:
#   push [message]   Stash current work (default command if omitted)
#   pop              Apply most recent stash and remove it
#   apply [ref]      Apply stash without removing it
#   list             Show all stashes with metadata
#   drop [ref]       Remove a specific stash (asks which if omitted; a non-interactive run
#                    needs the ref and exits 1 without it)
#   show [ref]       Show contents of a stash
#   clear            Remove ALL stashes (requires confirmation)
#
# Globals:
#   SCRIPT_DIR   - Directory containing this script
#   PROJECT_ROOT - Auto-detected git repo root (set by _config.sh)
# Returns:
#   0 on success, 1 on failure

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_confirm cgw_run_with_lock_retry cgw_set_non_interactive cgw_stopped_on_conflicts)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match stash_work.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done
ensure_no_stale_index_lock || exit 1

usage() {
  echo "Usage: ./scripts/git/stash_work.sh <command> [OPTIONS]"
  echo ""
  echo "Safe stash wrapper -- always includes untracked files (-u)."
  echo ""
  echo "Commands:"
  echo "  push [message]   Stash current work with optional description"
  echo "  pop              Apply and remove most recent stash"
  echo "  apply [ref]      Apply stash without removing it (default: stash@{0})"
  echo "  list             Show all stashes with branch and date"
  echo "  drop [ref]       Remove a specific stash (asks which if omitted; required when non-interactive)"
  echo "  show [ref]       Show diff for a stash (default: stash@{0})"
  echo "  clear            Remove ALL stashes (requires confirmation)"
  echo ""
  echo "Options (for push):"
  echo "  --include-index  Also stash staged changes (git stash push -S)"
  echo "  --no-untracked   Omit untracked files (not recommended)"
  echo ""
  echo "Options (for drop/clear):"
  echo "  --yes / --non-interactive / -y   Skip confirmation prompt (auto-proceed)."
  echo "  Also auto-detected: if stdin is not a TTY, drop/clear proceed without prompting."
  echo "  Piped answers are ignored then; set CGW_NON_INTERACTIVE=0 to read them from stdin."
  echo ""
  echo "Examples:"
  echo "  ./scripts/git/stash_work.sh push 'wip: half-done refactor'"
  echo "  ./scripts/git/stash_work.sh pop"
  echo "  ./scripts/git/stash_work.sh list"
  echo "  ./scripts/git/stash_work.sh apply stash@{2}"
  echo "  ./scripts/git/stash_work.sh drop stash@{0} --yes"
}

# Print a hash of the work tree's state: tracked changes against HEAD (index and work
# tree) plus the list of untracked paths. Two equal hashes mean a git command left the
# tree as it found it.
_stash_tree_fingerprint() {
  {
    git diff HEAD --binary 2>/dev/null
    git status --porcelain -z --untracked-files=all 2>/dev/null
  } | git hash-object --stdin
}

main() {
  if [[ $# -eq 0 ]]; then
    usage
    exit 0
  fi

  local command="$1"
  shift

  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  case "${command}" in
    push | save)
      local message=""
      local include_index=0
      local untracked=1

      while [[ $# -gt 0 ]]; do
        case "$1" in
          --include-index) include_index=1 ;;
          --no-untracked) untracked=0 ;;
          --help | -h)
            usage
            exit 0
            ;;
          -*)
            echo "[ERROR] Unknown flag: $1" >&2
            exit 1
            ;;
          *) message="$1" ;;
        esac
        shift
      done

      # Check for changes to stash
      if git diff --quiet && git diff --cached --quiet && [[ -z "$(git ls-files --others --exclude-standard)" ]]; then
        echo "[OK] Nothing to stash -- working tree is clean"
        exit 0
      fi

      local stash_args=()
      [[ ${untracked} -eq 1 ]] && stash_args+=("-u")
      [[ ${include_index} -eq 1 ]] && stash_args+=("-S")
      if [[ -n "${message}" ]]; then
        stash_args+=("--message" "${message}")
      fi

      echo "=== Stash Work ==="
      echo ""
      echo "Changes being stashed:"
      git status --short
      echo ""

      if cgw_run_with_lock_retry git stash push "${stash_args[@]}"; then
        echo ""
        echo "[OK] Stash created: $(git stash list | head -1)"
        echo ""
        echo "Working tree is now clean."
        echo "Restore with: ./scripts/git/stash_work.sh pop"
      else
        echo "[ERROR] Stash failed" >&2
        exit 1
      fi
      ;;

    pop)
      local ref="${1:-}"
      echo "=== Pop Stash ==="
      echo ""

      if [[ -z "$(git stash list 2>/dev/null)" ]]; then
        echo "[OK] No stashes to pop"
        exit 0
      fi

      local target="${ref:-stash@{0}}"
      # git stash pop takes a bare index too; spell it out so the advice below is valid git.
      [[ "${target}" =~ ^[0-9]+$ ]] && target="stash@{${target}}"
      echo "Applying: $(git stash list | grep "^${target}" || echo "${target}")"
      echo ""

      # Fingerprint the tree first: a pop that stops part-way (a -u stash whose untracked
      # file is already present) applies the tracked changes and only then fails, with no
      # conflict left behind -- that must not be reported as "not applied".
      local tree_before
      tree_before=$(_stash_tree_fingerprint)
      local pop_rc=0
      cgw_run_with_lock_retry git stash pop "${target}" || pop_rc=$?
      if [[ ${pop_rc} -eq 0 ]]; then
        echo ""
        echo "[OK] Stash applied and removed"
      elif [[ ${pop_rc} -eq ${CGW_RC_INDEX_LOCKED} ]]; then
        # The lock stopped git before it touched anything: the stash was not applied and is
        # the only copy of the work, so do NOT suggest dropping it.
        err "Stash pop blocked by the index lock -- stash ${target} was not applied and is still saved"
        echo "  Retry once the other git process finishes: ./scripts/git/stash_work.sh pop ${target}"
        exit 1
      elif cgw_stopped_on_conflicts; then
        echo "[ERROR] Stash pop failed -- conflicts may need manual resolution" >&2
        echo "  Resolve conflicts, then: git stash drop ${target}"
        exit 1
      elif [[ "$(_stash_tree_fingerprint)" != "${tree_before}" ]]; then
        # git applied part of the stash, then stopped. The stash still holds the rest.
        err "Stash pop stopped part-way -- some of stash ${target} was applied, the rest was not (see the error above)"
        echo "  The stash is still saved: do NOT drop it until every file is back."
        echo "  Move aside the untracked files git names, then restore them from the stash:"
        echo "    git checkout ${target}^3 -- <file>"
        exit 1
      else
        # No conflicted file: git refused before applying (a local change or an untracked
        # file in the way). The stash is the only copy of the work: never suggest drop.
        err "Stash pop refused by git -- stash ${target} was not applied and is still saved (see the error above)"
        echo "  Commit or stash the local changes git names, then: ./scripts/git/stash_work.sh pop ${target}"
        exit 1
      fi
      ;;

    apply)
      local ref="${1:-stash@{0}}"
      echo "=== Apply Stash (keeping stash) ==="
      echo ""

      if [[ -z "$(git stash list 2>/dev/null)" ]]; then
        echo "[OK] No stashes to apply"
        exit 0
      fi

      echo "Applying: $(git stash list | grep "^${ref}" || echo "${ref}")"
      echo ""

      if cgw_run_with_lock_retry git stash apply "${ref}"; then
        echo ""
        echo "[OK] Stash applied (stash retained -- use 'drop' to remove)"
      else
        echo "[ERROR] Stash apply failed" >&2
        exit 1
      fi
      ;;

    list)
      echo "=== Stash List ==="
      echo ""
      if [[ -z "$(git stash list 2>/dev/null)" ]]; then
        echo "  (no stashes)"
      else
        git stash list --format="%C(yellow)%gd%C(reset) %C(green)%cr%C(reset) on %C(cyan)%gs%C(reset)"
      fi
      ;;

    drop)
      local ref=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --yes | --non-interactive | -y) cgw_set_non_interactive ;;
          *) ref="$1" ;;
        esac
        shift
      done
      echo "=== Drop Stash ==="
      echo ""

      if [[ -z "$(git stash list 2>/dev/null)" ]]; then
        echo "[OK] No stashes to drop"
        exit 0
      fi

      # Without a terminal there is no one to answer: never guess a stash to drop.
      if [[ -z "${ref}" && "${CGW_NON_INTERACTIVE:-0}" == "1" ]]; then
        echo "Stashes:"
        git stash list
        echo "[ERROR] drop needs the stash name in a non-interactive run, e.g. drop 'stash@{0}'" >&2
        exit 1
      fi
      if [[ -z "${ref}" ]]; then
        echo "Stashes:"
        git stash list
        echo ""
        read -e -r -p "Which stash to drop? (e.g. stash@{0}): " ref
        [[ -z "${ref}" ]] && echo "Cancelled" && exit 0
      fi

      echo "Dropping: $(git stash list | grep "^${ref}" || echo "${ref}")"
      if cgw_confirm "Confirm drop?" --non-interactive accept; then
        cgw_run_with_lock_retry git stash drop "${ref}" && echo "[OK] Stash dropped"
      else
        echo "Cancelled"
      fi
      ;;

    show)
      local ref="${1:-stash@{0}}"
      echo "=== Stash Contents: ${ref} ==="
      echo ""
      git stash show -p "${ref}"
      ;;

    clear)
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --yes | --non-interactive | -y) cgw_set_non_interactive ;;
        esac
        shift
      done
      echo "=== Clear All Stashes ==="
      echo ""

      if [[ -z "$(git stash list 2>/dev/null)" ]]; then
        echo "[OK] No stashes to clear"
        exit 0
      fi

      echo "All stashes:"
      git stash list
      echo ""
      echo "[!] WARNING: This permanently removes ALL stashes listed above."
      if cgw_confirm "Type 'CLEAR' to confirm" --literal-token CLEAR --non-interactive accept; then
        cgw_run_with_lock_retry git stash clear && echo "[OK] All stashes cleared"
      else
        echo "Cancelled"
      fi
      ;;

    --help | -h | help)
      usage
      exit 0
      ;;

    *)
      echo "[ERROR] Unknown command: ${command}" >&2
      echo ""
      usage
      exit 1
      ;;
  esac
}

main "$@"
