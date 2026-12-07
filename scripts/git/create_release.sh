#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# create_release.sh - Create annotated version tags to trigger GitHub Releases
# Purpose: Create a properly annotated semver tag on the target branch.
#          Annotated tags store author, date, and message -- required for the
#          release.yml GitHub Actions workflow and distinguishable from backup tags.
# Usage: ./scripts/git/create_release.sh [OPTIONS] <version>
#
# Globals:
#   SCRIPT_DIR          - Directory containing this script
#   PROJECT_ROOT        - Auto-detected git repo root (set by _config.sh)
#   CGW_TARGET_BRANCH   - Branch that receives releases (default: main)
#   CGW_SYNC_TARGETS    - Downstream repos sync_downstream.sh updates after a pushed tag
# Arguments:
#   <version>           Version string: v1.2.3 or 1.2.3 (v prefix auto-added)
#   --message <msg>     Tag annotation message (default: "Release <version>")
#   --allow-non-semver  Accept any valid tag name (archive/snapshot tags); no v prefix added
#   --non-interactive   Skip prompts (automatic when stdin is not a TTY)
#   --dry-run           Show what would happen without tagging
#   --push              Push the tag to origin after creation
#   --no-sync           Skip the downstream sync that follows --push when CGW_SYNC_TARGETS is set
#   -h, --help          Show help
# Returns:
#   0 on success, 1 on failure, 3 tag pushed but the downstream sync failed

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_confirm cgw_net_git cgw_set_non_interactive)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match create_release.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done
ensure_no_stale_index_lock || exit 1

# validate_semver - Check that version matches vX.Y.Z or vX.Y.Z-suffix format.
validate_semver() {
  local ver="$1"
  if [[ ! "${ver}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([._-][a-zA-Z0-9._-]+)?$ ]]; then
    echo "[ERROR] Version '${ver}' does not match semver format (e.g. v1.2.3, v1.2.3-rc1)" >&2
    return 1
  fi
}

main() {
  local version=""
  local tag_message=""
  local dry_run=0
  local push_tag=0
  local allow_non_semver=0
  local no_sync=0
  # Signing: -1 = unset (use CGW_SIGN_TAGS), 0 = off, 1 = on
  local sign_flag=-1

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help | -h)
        echo "Usage: ./scripts/git/create_release.sh [OPTIONS] <version>"
        echo ""
        echo "Create an annotated version tag to trigger the GitHub Release workflow."
        echo "Must be run from the target branch (default: ${CGW_TARGET_BRANCH})."
        echo ""
        echo "Arguments:"
        echo "  <version>           Semver version: v1.2.3 or 1.2.3 (v prefix auto-added)"
        echo ""
        echo "Options:"
        echo "  --message <msg>     Annotation message (default: 'Release <version>')"
        echo "  --push              Push tag to origin after creation; then, when CGW_SYNC_TARGETS"
        echo "                      is set, run sync_downstream.sh --ref <version>"
        echo "  --no-sync           Skip that downstream sync"
        echo "  --sign              Create a GPG/SSH-signed tag (git tag -s)"
        echo "  --no-sign           Create an annotated tag only, even if CGW_SIGN_TAGS=1"
        echo "  --allow-non-semver  Accept any valid tag name (e.g. archive/old-api) instead of"
        echo "                      semver; the v prefix is not added and release.yml (v* only)"
        echo "                      will not fire"
        echo "  --non-interactive   Skip confirmation prompt (automatic when stdin is not a TTY)"
        echo "  --dry-run           Preview without creating tag"
        echo "  -h, --help          Show this help"
        echo ""
        echo "The annotated tag triggers release.yml (GitHub Actions) which creates"
        echo "a GitHub Release with auto-generated notes and source archives."
        echo ""
        echo "Environment:"
        echo "  CGW_REMOTE   Remote to push tag to (default: origin)"
        echo ""
        echo "Examples:"
        echo "  ./scripts/git/create_release.sh v1.0.0"
        echo "  ./scripts/git/create_release.sh v1.0.0 --message 'First stable release'"
        echo "  ./scripts/git/create_release.sh v1.0.0 --push"
        echo "  ./scripts/git/create_release.sh archive/pre-rewrite --allow-non-semver"
        exit 0
        ;;
      --message)
        tag_message="${2:-}"
        shift
        ;;
      --push) push_tag=1 ;;
      --no-sync) no_sync=1 ;;
      --sign) sign_flag=1 ;;
      --no-sign) sign_flag=0 ;;
      --allow-non-semver) allow_non_semver=1 ;;
      --non-interactive) cgw_set_non_interactive ;;
      --dry-run) dry_run=1 ;;
      -*)
        echo "[ERROR] Unknown flag: $1" >&2
        exit 1
        ;;
      *)
        version="$1"
        ;;
    esac
    shift
  done

  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  # Require version argument
  if [[ -z "${version}" ]]; then
    echo "[ERROR] Version argument required (e.g. v1.2.3)" >&2
    echo "Usage: ./scripts/git/create_release.sh v1.2.3" >&2
    exit 1
  fi

  if [[ ${allow_non_semver} -eq 1 ]]; then
    # Archive/snapshot tags: any valid ref name, used exactly as given.
    if [[ "${version}" == -* ]]; then
      echo "[ERROR] '${version}' starts with '-' and would be parsed as an option" >&2
      exit 1
    fi
    if ! git check-ref-format "refs/tags/${version}"; then
      echo "[ERROR] '${version}' is not a valid tag name" >&2
      exit 1
    fi
  else
    # Normalize: add v prefix if missing
    if [[ "${version}" != v* ]]; then
      version="v${version}"
    fi

    # Validate semver
    if ! validate_semver "${version}"; then
      exit 1
    fi
  fi

  # Check current branch
  local current_branch
  current_branch=$(git branch --show-current 2>/dev/null || true)
  if [[ -z "${current_branch}" ]]; then
    echo "[ERROR] Detached HEAD state -- checkout ${CGW_TARGET_BRANCH} first" >&2
    exit 1
  fi

  if [[ "${current_branch}" != "${CGW_TARGET_BRANCH}" ]]; then
    echo "[ERROR] Must be on target branch (${CGW_TARGET_BRANCH}), currently on: ${current_branch}" >&2
    echo "  git checkout ${CGW_TARGET_BRANCH}" >&2
    exit 1
  fi

  # Check for uncommitted changes
  if ! git diff-index --quiet HEAD -- 2>/dev/null; then
    echo "[ERROR] Uncommitted changes present -- commit before releasing" >&2
    git status --short >&2
    exit 1
  fi

  # Check tag does not already exist
  if git tag -l "${version}" | grep -q "^${version}$"; then
    echo "[ERROR] Tag '${version}' already exists" >&2
    echo "  List tags: git tag -l 'v*'" >&2
    exit 1
  fi

  # Default annotation message
  if [[ -z "${tag_message}" ]]; then
    tag_message="Release ${version}"
  fi

  # Resolve signing: --sign/--no-sign override; else fall back to CGW_SIGN_TAGS.
  # -s creates a signed annotated tag; -a creates an unsigned annotated tag.
  # Pro Git recommends signed tags for releases (§"Signing Your Work").
  local _do_sign=0
  if [[ "${sign_flag}" -eq 1 ]]; then
    _do_sign=1
  elif [[ "${sign_flag}" -lt 0 ]] && [[ "${CGW_SIGN_TAGS:-0}" == "1" ]]; then
    _do_sign=1
  fi
  local _tag_type_flag="-a"
  [[ "${_do_sign}" -eq 1 ]] && _tag_type_flag="-s"

  # Show preview
  echo "=== Create Release Tag ==="
  echo ""
  echo "  Version:  ${version}"
  echo "  Branch:   ${current_branch}"
  echo "  Commit:   $(git log -1 --format='%h %s')"
  echo "  Message:  ${tag_message}"
  local push_label="no (manual push required)"
  [[ ${push_tag} -eq 1 ]] && push_label="yes (after creation)"
  echo "  Push:     ${push_label}"
  local sign_label="annotated (unsigned)"
  [[ "${_do_sign}" -eq 1 ]] && sign_label="signed annotated (-s)"
  echo "  Signing:  ${sign_label}"
  local do_sync=0
  [[ -n "${CGW_SYNC_TARGETS:-}" && ${no_sync} -eq 0 ]] && do_sync=1
  if [[ ${do_sync} -eq 1 ]]; then
    if [[ ${push_tag} -eq 1 ]]; then
      echo "  Sync:     ${CGW_SYNC_TARGETS} (sync_downstream.sh, after the push)"
    else
      echo "  Sync:     after a manual push: ./scripts/git/sync_downstream.sh --ref ${version}"
    fi
  fi
  if [[ "${version}" != v* ]]; then
    echo "  Note:     not a v* tag -- release.yml (GitHub Release) will not fire"
  fi
  echo ""

  if [[ ${dry_run} -eq 1 ]]; then
    echo "--- Dry run: no tag created ---"
    echo "Command would be: git tag ${_tag_type_flag} '${version}' -m '${tag_message}'"
    [[ ${push_tag} -eq 1 ]] && echo "Followed by:       git push ${CGW_REMOTE} '${version}'"
    [[ ${push_tag} -eq 1 && ${do_sync} -eq 1 ]] && echo "Then:              ./scripts/git/sync_downstream.sh --ref '${version}'"
    exit 0
  fi

  # Confirm
  local _confirm_label="Create ${sign_label} tag '${version}'?"
  if ! cgw_confirm "${_confirm_label}" --non-interactive accept; then
    echo "[ERROR] Cancelled: no tag created" >&2
    exit 1
  fi

  # Create annotated (or signed annotated) tag
  if git tag "${_tag_type_flag}" "${version}" -m "${tag_message}"; then
    echo "[OK] Created ${sign_label}: ${version}"
    if [[ "${_do_sign}" -eq 1 ]]; then
      echo "  Verify with: git tag -v ${version}"
    fi
  else
    echo "[ERROR] Failed to create tag" >&2
    exit 1
  fi

  # Push tag if requested
  if [[ ${push_tag} -eq 1 ]]; then
    echo "Pushing tag to ${CGW_REMOTE}..."
    if cgw_net_git push "${CGW_REMOTE}" "${version}"; then
      echo "[OK] Tag pushed: ${version}"
      echo ""
      if [[ "${version}" == v* ]]; then
        echo "GitHub Release workflow triggered."
      else
        echo "Not a v* tag -- no GitHub Release workflow triggered."
      fi
      echo "Check: https://github.com/$(git remote get-url "${CGW_REMOTE}" | sed 's|.*github.com[:/]||;s|\.git$||')/actions"
      if [[ ${do_sync} -eq 1 ]]; then
        echo ""
        if ! bash "${SCRIPT_DIR}/sync_downstream.sh" --ref "${version}"; then
          echo "[ERROR] Tag ${version} is pushed, but the downstream sync failed. After the fix, rerun:" >&2
          echo "  ./scripts/git/sync_downstream.sh --ref ${version}" >&2
          exit 3
        fi
      fi
    else
      echo "[ERROR] Failed to push tag. Push manually:" >&2
      echo "  git push ${CGW_REMOTE} ${version}" >&2
      exit 1
    fi
  else
    echo ""
    if [[ "${version}" == v* ]]; then
      echo "Next step -- push to trigger GitHub Release:"
    else
      echo "Next step -- push the tag:"
    fi
    echo "  git push ${CGW_REMOTE} ${version}"
    if [[ ${do_sync} -eq 1 ]]; then
      echo "  ./scripts/git/sync_downstream.sh --ref ${version}"
    fi
  fi
}

main "$@"
