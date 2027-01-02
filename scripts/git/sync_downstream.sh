#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# sync_downstream.sh - Push this CGW checkout's tooling to the repos that vendor it
# Purpose: Run from the claude-git-workflow checkout, usually by create_release.sh after a
#          release tag is pushed. For each downstream repo it makes a worktree off that repo's
#          default branch, runs sync_cgw_tooling.sh there from a clean export of <ref>, and
#          pushes a chore/sync-cgw-<tag or sha> branch with the one sync commit, ready for a PR.
#          A repo path that does not exist on this machine is skipped, so one CGW_SYNC_TARGETS
#          value can list the clone on every machine. Two paths with the same origin URL are
#          one repo: only the first is synced.
# Usage: ./scripts/git/sync_downstream.sh [OPTIONS] [<repo path>...]
#
# Globals:
#   PROJECT_ROOT       - This CGW checkout (set by _config.sh)
#   CGW_SYNC_TARGETS   - Space-separated repo paths, used when no path is given
# Arguments:
#   --ref <ref>        CGW tag or commit to sync (default: HEAD)
#   --dry-run          Show what each repo would get; push nothing (still fetches)
#   --non-interactive  Accepted for symmetry (the script never prompts)
#   -h, --help         Show help
# Returns:
#   0 every repo synced, already current, or skipped; 1 a repo failed; 2 usage error

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_log_dir cgw_net_git cgw_set_non_interactive)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match sync_downstream.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done

_usage() {
  cat <<'EOF'
Usage: ./scripts/git/sync_downstream.sh [OPTIONS] [<repo path>...]

Sync this claude-git-workflow checkout's tooling into each downstream repo (the paths
given, else CGW_SYNC_TARGETS), as one pushed branch per repo, ready for a PR.

Options:
  --ref <ref>        CGW tag or commit to sync (default: HEAD). A tag names the branch
                     chore/sync-cgw-<tag>; anything else, chore/sync-cgw-<short sha>
  --dry-run          Show what each repo would get; push nothing (still fetches)
  --non-interactive  Accepted for symmetry (the script never prompts)
  -h, --help         Show this help

Each repo: a path missing on this machine, a repeat of an origin URL already synced, or a
branch already on origin is skipped. Otherwise the repo gets a worktree off its default
branch (origin/HEAD), sync_cgw_tooling.sh runs there in a clean environment (this repo's
CGW_* settings do not leak in), and the branch is pushed with the repo's push_validated.sh.
The worktree is removed afterwards, or kept and named when a step fails. The PR text
draft and the create_pr.sh command are printed for each pushed branch.

A kept worktree and its branch block a rerun; the error prints the commands to remove them.

Exit: 0 every repo synced, current or skipped; 1 a repo failed; 2 usage error.

Examples:
  ./scripts/git/sync_downstream.sh --ref v1.4.0
  ./scripts/git/sync_downstream.sh --dry-run ../claude-dotfiles
EOF
}

# _run_clean <dir> <command...>: run a command in <dir> with none of this checkout's CGW_*
# settings, so the downstream repo's own .cgw.conf and defaults apply.
_run_clean() {
  local dir="$1" v
  shift
  local -a drop=(-u SCRIPT_DIR)
  while IFS= read -r v; do
    drop+=(-u "${v}")
  done < <(compgen -e | grep -E '^(CGW_|CLAUDE_GIT_)')
  (cd "${dir}" && env "${drop[@]}" PROJECT_ROOT="${dir}" CGW_NON_INTERACTIVE=1 "$@")
}

_SRC=""
_TMP=""
_DRY_RUN=0
_BRANCH=""
_REF_LABEL=""
_FAILED=0
declare -A _SEEN_URLS=()

# shellcheck disable=SC2329 # run by the EXIT trap
_cleanup() {
  if [[ -n "${_SRC}" && -d "${_SRC}" ]]; then
    git -C "${PROJECT_ROOT}" worktree remove --force "${_SRC}" >/dev/null 2>&1 || true
  fi
  # Empty unless a failed repo's worktree is kept there for inspection.
  [[ -n "${_TMP}" ]] && rmdir "${_TMP}" 2>/dev/null
  return 0
}

# _sync_one <repo path>: returns 0 synced / current / skipped, 1 failed.
_sync_one() {
  local target="$1"
  if ! git -C "${target}" rev-parse --git-dir >/dev/null 2>&1; then
    echo "[SKIP] ${target}: no git repository at this path on this machine"
    return 0
  fi
  target="$(git -C "${target}" rev-parse --show-toplevel)"

  local url
  if ! url="$(git -C "${target}" remote get-url origin 2>/dev/null)"; then
    err "${target}: no origin remote"
    return 1
  fi
  if [[ -n "${_SEEN_URLS[${url}]+x}" ]]; then
    echo "[SKIP] ${target}: same origin as ${_SEEN_URLS[${url}]} (${url})"
    return 0
  fi
  _SEEN_URLS[${url}]="${target}"

  if ! cgw_net_git -C "${target}" fetch --quiet origin; then
    err "${target}: fetch from origin failed"
    return 1
  fi
  if [[ ${_DRY_RUN} -eq 0 ]] ||
    ! git -C "${target}" symbolic-ref --quiet refs/remotes/origin/HEAD >/dev/null 2>&1; then
    cgw_net_git -C "${target}" remote set-head origin --auto >/dev/null 2>&1 || true
  fi
  local base
  base="$(git -C "${target}" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)"
  base="${base#origin/}"
  if [[ -z "${base}" ]]; then
    err "${target}: cannot tell the default branch (refs/remotes/origin/HEAD is not set)"
    return 1
  fi

  if git -C "${target}" rev-parse --verify --quiet "refs/remotes/origin/${_BRANCH}" >/dev/null; then
    echo "[SKIP] ${target}: ${_BRANCH} is already on origin (an earlier run, or another machine)"
    return 0
  fi
  if git -C "${target}" rev-parse --verify --quiet "refs/heads/${_BRANCH}" >/dev/null; then
    err "${target}: local branch ${_BRANCH} exists but is not on origin (an earlier run that failed?)"
    local kept
    kept="$(git -C "${target}" worktree list --porcelain |
      awk -v b="branch refs/heads/${_BRANCH}" '/^worktree /{w=substr($0,10)} $0==b{print w}')"
    if [[ -n "${kept}" ]]; then
      echo "  It is checked out in the kept worktree ${kept}. To start over:" >&2
      echo "    git -C '${target}' worktree remove --force '${kept}' && git -C '${target}' branch -D ${_BRANCH}" >&2
    else
      echo "  To start over: git -C '${target}' branch -D ${_BRANCH}" >&2
    fi
    return 1
  fi

  if [[ ${_DRY_RUN} -eq 1 ]]; then
    echo "[DRY-RUN] ${target}: would sync ${_REF_LABEL} onto origin/${base} as ${_BRANCH} and push it"
    return 0
  fi

  local wt
  wt="${_TMP}/$(basename "${target}")-${#_SEEN_URLS[@]}"
  if ! git -C "${target}" worktree add --quiet --no-track -b "${_BRANCH}" "${wt}" "origin/${base}"; then
    err "${target}: cannot make a worktree for ${_BRANCH}"
    return 1
  fi

  local log
  log="$(cgw_log_dir)/sync_downstream_$(basename "${target}")_$$.log"
  mkdir -p "$(dirname "${log}")"
  if ! _run_clean "${wt}" bash "${_SRC}/scripts/git/sync_cgw_tooling.sh" --from "${_SRC}" --no-pull >"${log}" 2>&1; then
    err "${target}: sync_cgw_tooling.sh failed (log: ${log}); the worktree is kept at ${wt}"
    tail -n 5 "${log}" >&2
    return 1
  fi

  local commits
  commits="$(git -C "${wt}" rev-list --count "origin/${base}..HEAD")"
  if [[ "${commits}" -eq 0 ]]; then
    git -C "${target}" worktree remove --force "${wt}" >/dev/null 2>&1 || true
    git -C "${target}" branch -D "${_BRANCH}" >/dev/null 2>&1 || true
    echo "[OK] ${target}: already current with ${_REF_LABEL}; nothing pushed"
    return 0
  fi

  # configure.sh writes absolute paths of the folder it runs in (the guardrail command in
  # .agents/hooks.json). A repo that tracks such a file would get this temporary path. Look for
  # the random name mktemp made: on Windows one folder has several spellings (/tmp/..., the 8.3
  # C:/Users/RUNNER~1/... from cygpath, the long path from git), and that name is in all of them.
  local f content
  local -a leaked=()
  while IFS= read -r f; do
    # Read the file whole first: grep -q stops at the first match, and under pipefail the
    # SIGPIPE that git show then gets would make a leak look like no match.
    content="$(git -C "${wt}" show "HEAD:${f}" 2>/dev/null)"
    grep -qF -e "${_TMP##*/}" <<<"${content}" && leaked+=("${f}")
  done < <(git -C "${wt}" diff --name-only "origin/${base}..HEAD")
  if [[ ${#leaked[@]} -gt 0 ]]; then
    err "${target}: the sync commit records the temporary worktree path in: ${leaked[*]}"
    echo "  These files hold a machine-local path: untrack them in ${target} (git rm --cached, then .gitignore), and rerun. Nothing was pushed; the worktree is kept at ${wt}" >&2
    return 1
  fi

  if ! _run_clean "${wt}" bash "${wt}/scripts/git/push_validated.sh" --non-interactive >>"${log}" 2>&1; then
    err "${target}: push of ${_BRANCH} failed (log: ${log}); the worktree is kept at ${wt}"
    tail -n 5 "${log}" >&2
    return 1
  fi

  local body sha
  sha="$(git -C "${_SRC}" rev-parse --short HEAD)"
  body="$(cgw_log_dir)/sync_downstream_$(basename "${target}")_${_BRANCH//\//-}.md"
  {
    echo "## Summary"
    echo ""
    echo "Syncs the vendored CGW git tooling from claude-git-workflow \`${_REF_LABEL}\` (\`${sha}\`)."
    echo ""
    echo "Made with \`sync_downstream.sh\`, which runs \`sync_cgw_tooling.sh --from <CGW export of ${_REF_LABEL}> --no-pull\` in a worktree off \`${base}\`."
    echo ""
    echo "Changed files:"
    echo ""
    # shellcheck disable=SC2016 # literal backticks: Markdown code spans
    git -C "${wt}" diff --name-only "origin/${base}..HEAD" | sed 's/^/- `/; s/$/`/'
  } >"${body}"

  git -C "${target}" worktree remove --force "${wt}" >/dev/null 2>&1 ||
    echo "  [!] could not remove the worktree ${wt}; remove it with: git -C '${target}' worktree remove --force '${wt}'"

  echo "[OK] ${target}: pushed ${_BRANCH} ($(git -C "${target}" rev-parse --short "refs/heads/${_BRANCH}"), onto origin/${base})"
  echo "  PR text draft: ${body}"
  echo "  Open the PR:   (cd '${target}' && bash '${PROJECT_ROOT}/scripts/git/create_pr.sh' --source ${_BRANCH} --target ${base} --title 'chore: sync CGW git tooling' --body-file '${body}')"
  return 0
}

main() {
  local ref="HEAD"
  local -a targets=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h | --help)
        _usage
        exit 0
        ;;
      --ref)
        if [[ -z "${2:-}" || "${2}" == -* ]]; then
          echo "[ERROR] --ref needs a tag or commit" >&2
          exit 2
        fi
        ref="$2"
        shift
        ;;
      --ref=*) ref="${1#*=}" ;;
      --dry-run) _DRY_RUN=1 ;;
      --non-interactive) cgw_set_non_interactive ;;
      -*)
        echo "[ERROR] Unknown flag: $1 (see --help)" >&2
        exit 2
        ;;
      *) targets+=("$1") ;;
    esac
    shift
  done

  if [[ ${#targets[@]} -eq 0 ]]; then
    # shellcheck disable=SC2206 # space-separated paths by design, like CGW_LOCAL_FILES
    targets=(${CGW_SYNC_TARGETS:-})
  fi
  if [[ ${#targets[@]} -eq 0 ]]; then
    echo "[ERROR] No downstream repo: pass a path or set CGW_SYNC_TARGETS in .cgw.conf" >&2
    exit 2
  fi

  if [[ ! -f "${PROJECT_ROOT}/skill/SKILL.md" || ! -f "${PROJECT_ROOT}/scripts/git/sync_cgw_tooling.sh" ]]; then
    echo "[ERROR] ${PROJECT_ROOT} is not a claude-git-workflow checkout; run sync_downstream.sh from one" >&2
    exit 2
  fi

  local sha
  if ! sha="$(git -C "${PROJECT_ROOT}" rev-parse --verify --quiet "${ref}^{commit}")"; then
    echo "[ERROR] --ref ${ref} is not a commit in ${PROJECT_ROOT}" >&2
    exit 2
  fi
  if git -C "${PROJECT_ROOT}" rev-parse --verify --quiet "refs/tags/${ref}" >/dev/null; then
    _REF_LABEL="${ref}"
  else
    _REF_LABEL="${sha:0:7}"
  fi
  _BRANCH="chore/sync-cgw-${_REF_LABEL}"

  echo "=== Sync downstream repos to claude-git-workflow ${_REF_LABEL} ==="
  if [[ ${_DRY_RUN} -eq 0 ]]; then
    _TMP="$(mktemp -d 2>/dev/null || mktemp -d -t 'cgw-downstream.XXXXXX')"
    _SRC="${_TMP}/cgw-src"
    trap _cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    # A clean export of <ref>: the sync copies files from disk, so the working tree (another
    # branch, or edits not committed) must not reach the downstream repos.
    if ! git -C "${PROJECT_ROOT}" worktree add --quiet --detach "${_SRC}" "${sha}"; then
      echo "[ERROR] cannot export ${_REF_LABEL} to a worktree" >&2
      exit 1
    fi
  fi

  local t
  for t in "${targets[@]}"; do
    _sync_one "${t}" || _FAILED=$((_FAILED + 1))
  done

  if [[ ${_FAILED} -gt 0 ]]; then
    echo "[ERROR] ${_FAILED} downstream repo(s) failed; see the lines above" >&2
    exit 1
  fi
  exit 0
}

main "$@"
