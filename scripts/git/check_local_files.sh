#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# check_local_files.sh — verify no local-only files are tracked in git.
# Used by CI (branch-protection.yml) and can be run locally.
# Reads CGW_LOCAL_FILES from .cgw.conf (if present) or built-in defaults.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_filter_local_files)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match check_local_files.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h | --help)
      echo "Usage: ./scripts/git/check_local_files.sh"
      echo ""
      echo "Verify no local-only files (CGW_LOCAL_FILES) are tracked in git."
      exit 0
      ;;
    *)
      err "Unknown option: $1"
      echo "Usage: ./scripts/git/check_local_files.sh" >&2
      exit 1
      ;;
  esac
done

mapfile -t hits < <(git ls-files | cgw_filter_local_files || true)
if ((${#hits[@]} > 0)); then
  err "Local-only files are tracked in git:"
  printf '  - %s\n' "${hits[@]}" >&2
  echo "" >&2
  echo "Fix: git rm --cached <file>" >&2
  exit 1
fi
echo "[OK] No local-only files tracked"
