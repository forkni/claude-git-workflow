#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# create_pr.sh - Create a GitHub pull request from source to target branch
# Purpose: Open a PR to trigger GitHub Actions
# Usage: ./scripts/git/create_pr.sh [OPTIONS]
#
# Globals:
#   SCRIPT_DIR             - Directory containing this script
#   PROJECT_ROOT           - Auto-detected git repo root (set by _config.sh)
#   logfile                - Set by init_logging
#   CGW_SOURCE_BRANCH      - Head branch for the PR (no default; --source or .cgw.conf)
#   CGW_TARGET_BRANCH      - Base branch for the PR (default: main)
#
# Passes gh an explicit --repo resolved from CGW_REMOTE's own URL (see
# cgw_remote_owner_repo in _common.sh). Without this, `gh pr create` resolves
# its own target repo and -- when CGW_REMOTE is a fork -- defaults to the
# fork's parent/upstream repo instead of CGW_REMOTE itself. If CGW_REMOTE's
# URL isn't a resolvable github.com URL, this script aborts rather than
# falling back to gh's own (unsafe) resolution.
#
# Cross-repo PR (fork -> upstream): --base-remote <name> names the remote whose
# repo receives the PR. CGW_REMOTE stays the head remote (where the source
# branch lives). When the two remotes resolve to different repos, --head is
# owner-qualified (<head-owner>:<branch>), the target branch is checked on the
# base remote, and the source and target may share a name.
# Arguments:
#   --title <title>        Override auto-generated PR title
#   --task <id>            Append " [<id>]" to the title (tracker id such as TZ-123,
#                          or no-task); repeatable, one bracket per id
#   --body <text>          Use <text> as the PR body (replaces the commit-log body)
#   --body-file <path>     Read the PR body from <path> (relative to the caller's cwd)
#   --draft                Create PR as draft (not ready for review)
#   --non-interactive      Accept all defaults, no prompts
#   --dry-run              Preview PR details without creating
#   --source <branch>      Override source (head) branch for this invocation
#   --target <branch>      Override target (base) branch for this invocation
#   --base-remote <name>   Remote of the repo that receives the PR (default: CGW_REMOTE)
#   -h, --help             Show help
# Output: the last line of a created PR is "NEXT: (1) <step> (2) <step>": the CI gate, then a
#   review. The script runs none of them.
# Returns:
#   0 on successful PR creation, 1 on failure

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_config_value_without_env cgw_net_git cgw_printed_call cgw_remote_branch_exists
  cgw_remote_owner_repo cgw_require_gh cgw_rev_count cgw_set_non_interactive)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match create_pr.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done

main() {
  local pr_title=""
  local task_ids=()
  local body_text="" body_file="" body_source=""
  local draft=0
  local non_interactive=0
  local dry_run=0
  local src_branch="${CGW_SOURCE_BRANCH}"
  local tgt_branch="${CGW_TARGET_BRANCH}"
  local base_remote=""

  # No TTY on stdin already set CGW_NON_INTERACTIVE=1 in _config.sh (ADR-0008).

  [[ "${CGW_NON_INTERACTIVE:-0}" == "1" ]] && non_interactive=1

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help | -h)
        echo "Usage: ./scripts/git/create_pr.sh [OPTIONS]"
        echo ""
        echo "Create a GitHub PR from source to target branch."
        echo "Triggers GitHub Actions workflows."
        echo ""
        echo "Options:"
        echo "  --title <title>     Override auto-generated PR title"
        echo "  --task <id>         Append ' [<id>]' to the title: a tracker id such as TZ-123,"
        echo "                      or no-task. Repeatable; an id already in the title is not added again"
        echo "  --body <text>       Use <text> as the PR body (replaces the commit-log body)"
        echo "  --body-file <path>  Read the PR body from <path> (not '-'; stdin is the title prompt)"
        echo "  --draft             Create as draft PR (not ready for review)"
        echo "  --non-interactive   Accept all defaults, no prompts"
        echo "  --dry-run           Preview PR details without creating"
        echo "  --source <branch>   Override source (head) branch for this invocation"
        echo "  --target <branch>   Override target (base) branch for this invocation"
        echo "  --base-remote <name>"
        echo "                      Remote of the repo that receives the PR (default: \${CGW_REMOTE})."
        echo "                      A fork's upstream remote here opens a cross-repo PR with"
        echo "                      --head <fork-owner>:<branch>"
        echo "  -h, --help          Show this help"
        echo ""
        echo "Branches:"
        echo "  Head (from): ${src_branch}"
        echo "  Base (into): ${tgt_branch}"
        echo ""
        echo "Environment:"
        echo "  CGW_NON_INTERACTIVE=1   Same as --non-interactive"
        echo "  CGW_NON_INTERACTIVE=0   Read answers from stdin (piped answers are ignored otherwise)"
        echo "  CGW_SOURCE_BRANCH       Default source branch"
        echo "  CGW_TARGET_BRANCH       Default target branch"
        echo "  CGW_REMOTE              Remote name (default: origin)"
        echo ""
        echo "Output:"
        echo "  The last line for a created PR is 'NEXT: (1) CI gate: <command> (2) a review ...': the"
        echo "  steps that usually follow. None of them is run."
        echo ""
        echo "Prerequisites:"
        echo "  gh CLI installed and authenticated (gh auth login)"
        echo ""
        echo "Note:"
        echo "  Passes gh an explicit --repo resolved from \${CGW_REMOTE}'s URL, so a fork"
        echo "  remote targets itself instead of gh's default (the fork's parent repo)."
        echo "  To open the PR in the parent repo instead, pass --base-remote <its remote>."
        exit 0
        ;;
      --title)
        if [[ $# -lt 2 ]] || [[ -z "${2:-}" ]]; then
          err "--title requires a non-empty value"
          exit 1
        fi
        pr_title="${2}"
        shift 2
        ;;
      --task)
        # PROJECT-123 style (letters/digits, a dash, a number), or the explicit no-task marker.
        if [[ $# -lt 2 ]] || ! [[ "${2:-}" =~ ^([A-Za-z][A-Za-z0-9]*-[0-9]+|no-task)$ ]]; then
          err "--task requires an id like TZ-123, or no-task"
          exit 1
        fi
        task_ids+=("${2}")
        shift 2
        ;;
      --body)
        if [[ $# -lt 2 ]] || [[ -z "${2:-}" ]]; then
          err "--body requires a non-empty value"
          exit 1
        fi
        if [[ -n "${body_source}" ]]; then
          err "--body and --body-file are mutually exclusive"
          exit 1
        fi
        body_text="${2}"
        body_source="--body"
        shift 2
        ;;
      --body-file)
        if [[ $# -lt 2 ]] || [[ -z "${2:-}" ]]; then
          err "--body-file requires a path"
          exit 1
        fi
        if [[ -n "${body_source}" ]]; then
          err "--body and --body-file are mutually exclusive"
          exit 1
        fi
        if [[ "${2}" == "-" ]]; then
          err "--body-file does not accept '-' (stdin is used for the title prompt)"
          exit 1
        fi
        # Read now, before the cd to PROJECT_ROOT below, so a relative path
        # resolves against the caller's cwd.
        if [[ ! -r "${2}" ]] || [[ -d "${2}" ]]; then
          err "--body-file: cannot read '${2}'"
          exit 1
        fi
        body_text=$(cat "${2}")
        if [[ -z "${body_text//[[:space:]]/}" ]]; then
          err "--body-file: '${2}' is empty"
          exit 1
        fi
        body_file="${2}"
        body_source="--body-file"
        shift 2
        ;;
      --draft)
        draft=1
        shift
        ;;
      --non-interactive)
        non_interactive=1
        cgw_set_non_interactive
        shift
        ;;
      --dry-run)
        dry_run=1
        shift
        ;;
      --source)
        src_branch="${2:-}"
        if [[ -z "${src_branch}" ]]; then
          err "--source requires a branch name"
          exit 1
        fi
        shift 2
        ;;
      --target)
        tgt_branch="${2:-}"
        if [[ -z "${tgt_branch}" ]]; then
          err "--target requires a branch name"
          exit 1
        fi
        shift 2
        ;;
      --base-remote)
        if [[ $# -lt 2 ]] || [[ -z "${2:-}" ]]; then
          err "--base-remote requires a remote name"
          exit 1
        fi
        base_remote="${2}"
        shift 2
        ;;
      *)
        err "Unknown flag: $1"
        exit 1
        ;;
    esac
  done

  init_logging "create_pr"

  {
    echo "========================================="
    echo "Create PR Log"
    echo "========================================="
    echo "Start Time: $(date)"
    echo "Source: ${src_branch} -> Target: ${tgt_branch}"
    echo ""
  } >"$logfile"

  local caller_dir="${PWD}"
  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  echo "=== Create Pull Request ===" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  # [1/4] Validate prerequisites
  log_section_start "PREREQUISITES" "$logfile"

  if ! cgw_require_gh; then
    log_section_end "PREREQUISITES" "$logfile" "1"
    exit 1
  fi

  echo "[OK] gh CLI installed and authenticated" | tee -a "$logfile"
  log_section_end "PREREQUISITES" "$logfile" "0"
  echo "" | tee -a "$logfile"

  # [2/4] Validate branch state
  log_section_start "BRANCH VALIDATION" "$logfile"

  local current_branch
  current_branch=$(git branch --show-current)
  echo "Current branch: ${current_branch}" | tee -a "$logfile"
  echo "PR: ${src_branch} -> ${tgt_branch}" | tee -a "$logfile"

  # CGW_SOURCE_BRANCH has no default (see _config.sh); same message as validate_branch_pair.
  if [[ -z "${src_branch}" ]]; then
    err "No source branch configured. Pass --source <branch>, or set CGW_SOURCE_BRANCH in .cgw.conf."
    [[ -n "${current_branch}" ]] && echo "  The current branch is '${current_branch}': pass --source ${current_branch}" >&2
    log_section_end "BRANCH VALIDATION" "$logfile" "1"
    exit 1
  fi

  # Resolve both sides of the PR before the same-name check below: a cross-repo
  # PR (fork -> upstream) may use one branch name on both sides.
  [[ -z "${base_remote}" ]] && base_remote="${CGW_REMOTE}"
  if ! git remote get-url "${base_remote}" >/dev/null 2>&1; then
    err "No remote named '${base_remote}' (list them with: git remote -v)"
    log_section_end "BRANCH VALIDATION" "$logfile" "1"
    exit 1
  fi

  # Resolve an explicit --repo for gh from the base remote's own URL. Without
  # it, `gh pr create` resolves the target repo itself and -- when the remote
  # is a fork -- defaults to the fork's parent/upstream repo, opening (or
  # failing to open) the PR against the wrong repository.
  local pr_repo="" head_repo="" cross_repo=0 head_ref="${src_branch}"
  if ! pr_repo=$(cgw_remote_owner_repo "${base_remote}"); then
    err_tee "[ERROR] Could not determine ${base_remote}'s owner/repo from its configured URL (checked pushurl, then url)."
    err_tee "[ERROR] Refusing to run 'gh pr create' without an explicit --repo -- gh's own"
    err_tee "[ERROR] resolution defaults to the parent/upstream repo when ${base_remote} is a fork."
    err_tee "[ERROR] Fix: run 'git remote -v' and confirm ${base_remote} is a github.com SSH/HTTPS URL."
    log_section_end "BRANCH VALIDATION" "$logfile" "1"
    exit 1
  fi
  if [[ "${base_remote}" != "${CGW_REMOTE}" ]]; then
    if ! head_repo=$(cgw_remote_owner_repo "${CGW_REMOTE}"); then
      err_tee "[ERROR] Could not determine ${CGW_REMOTE}'s owner/repo from its configured URL (checked pushurl, then url)."
      err_tee "[ERROR] A PR into ${pr_repo} needs it for the owner-qualified --head <owner>:${src_branch}."
      log_section_end "BRANCH VALIDATION" "$logfile" "1"
      exit 1
    fi
    # GitHub owner and repo names are case-insensitive.
    if [[ "${head_repo,,}" != "${pr_repo,,}" ]]; then
      # <owner>:<branch> names the head by owner only. When the fork and the
      # base repo share an owner, GitHub needs the head repo as well, which
      # gh pr create does not send: the head could resolve to the base repo's
      # own branch. Refuse until that case is supported.
      local head_owner="${head_repo%%/*}" base_owner="${pr_repo%%/*}"
      if [[ "${head_owner,,}" == "${base_owner,,}" ]]; then
        err_tee "[ERROR] ${head_repo} and ${pr_repo} have the same owner: --head ${head_owner}:${src_branch} cannot name the fork."
        err_tee "[ERROR] Cross-repo PRs between two repos of one owner are not supported; open this PR on GitHub."
        log_section_end "BRANCH VALIDATION" "$logfile" "1"
        exit 1
      fi
      cross_repo=1
      head_ref="${head_owner}:${src_branch}"
    fi
  fi
  if [[ ${cross_repo} -eq 1 ]]; then
    echo "Repo: ${pr_repo} (cross-repo PR: head ${head_ref} from ${CGW_REMOTE} = ${head_repo})" | tee -a "$logfile"
  else
    echo "Repo: ${pr_repo} (explicit -- avoids gh defaulting to a parent repo if ${base_remote} is a fork)" | tee -a "$logfile"
  fi

  if [[ ${cross_repo} -eq 0 ]] && [[ "${src_branch}" == "${tgt_branch}" ]]; then
    err "Source and target branch are the same: ${src_branch}"
    log_section_end "BRANCH VALIDATION" "$logfile" "1"
    exit 1
  fi

  # Verify source branch exists locally and remotely
  if ! git show-ref --verify "refs/heads/${src_branch}" >/dev/null 2>&1; then
    err "Source branch '${src_branch}' does not exist locally"
    echo "  Create it with: git checkout -b ${src_branch}" >&2
    log_section_end "BRANCH VALIDATION" "$logfile" "1"
    exit 1
  fi

  if ! cgw_remote_branch_exists "${CGW_REMOTE}" "${src_branch}"; then
    err "Source branch '${src_branch}' not pushed to ${CGW_REMOTE}"
    echo "  Push it with: ./scripts/git/push_validated.sh" >&2
    log_section_end "BRANCH VALIDATION" "$logfile" "1"
    exit 1
  fi

  # Verify target branch exists on the base remote
  if ! cgw_remote_branch_exists "${base_remote}" "${tgt_branch}"; then
    err "Target branch '${tgt_branch}' does not exist on ${base_remote}"
    if [[ "${base_remote}" == "${CGW_REMOTE}" ]]; then
      echo "  Create it with: ./scripts/git/push_validated.sh --branch ${tgt_branch}" >&2
    else
      echo "  Check the branch name with: git ls-remote --heads ${base_remote}" >&2
    fi
    log_section_end "BRANCH VALIDATION" "$logfile" "1"
    exit 1
  fi

  # Fetch latest remote refs so comparisons below use current state
  local fetch_ok=1
  if [[ "${base_remote}" == "${CGW_REMOTE}" ]]; then
    cgw_net_git fetch "${CGW_REMOTE}" "${src_branch}" "${tgt_branch}" 2>/dev/null || fetch_ok=0
  else
    cgw_net_git fetch "${CGW_REMOTE}" "${src_branch}" 2>/dev/null || fetch_ok=0
    cgw_net_git fetch "${base_remote}" "${tgt_branch}" 2>/dev/null || fetch_ok=0
  fi
  if [[ ${fetch_ok} -eq 0 ]]; then
    echo "[!] WARNING: git fetch failed -- comparisons may use stale refs" | tee -a "$logfile"
  fi

  # Warn if local source branch has commits not yet pushed to remote
  local local_sha remote_sha
  local_sha=$(git rev-parse "${src_branch}" 2>/dev/null || true)
  remote_sha=$(git rev-parse "${CGW_REMOTE}/${src_branch}" 2>/dev/null || true)
  if [[ -n "${local_sha}" ]] && [[ "${local_sha}" != "${remote_sha}" ]]; then
    echo "[!] WARNING: Local ${src_branch} differs from ${CGW_REMOTE}/${src_branch}" | tee -a "$logfile"
    echo "  Local commits may not appear in the PR. Push first with: ./scripts/git/push_validated.sh" | tee -a "$logfile"
  fi

  # Check for commits ahead of target
  local commits_ahead
  if ! commits_ahead=$(cgw_rev_count "${base_remote}/${tgt_branch}" "${CGW_REMOTE}/${src_branch}"); then
    err "Cannot determine commit distance between ${base_remote}/${tgt_branch} and ${CGW_REMOTE}/${src_branch}"
    log_section_end "BRANCH VALIDATION" "$logfile" "1"
    exit 1
  fi

  if [[ "${commits_ahead}" == "0" ]]; then
    echo "[!] No commits ahead of ${base_remote}/${tgt_branch} -- nothing to PR" | tee -a "$logfile"
    log_section_end "BRANCH VALIDATION" "$logfile" "1"
    exit 1
  fi

  echo "[OK] ${commits_ahead} commit(s) ahead of ${tgt_branch}" | tee -a "$logfile"
  log_section_end "BRANCH VALIDATION" "$logfile" "0"
  echo "" | tee -a "$logfile"

  # [3/4] Generate PR title and body
  log_section_start "PR CONTENT" "$logfile"

  local commit_log
  commit_log=$(git log --oneline "${base_remote}/${tgt_branch}..${CGW_REMOTE}/${src_branch}" 2>/dev/null)

  # Auto-generate title if not provided
  if [[ -z "${pr_title}" ]]; then
    if [[ "${commits_ahead}" == "1" ]]; then
      # Single commit: use its subject line
      pr_title=$(git log -1 --format="%s" "${CGW_REMOTE}/${src_branch}" 2>/dev/null)
    else
      # Multiple commits: generic merge title
      pr_title="merge: ${src_branch} -> ${tgt_branch}"
      # Cross-repo with one name on both sides would read "merge: main -> main".
      [[ ${cross_repo} -eq 1 ]] && pr_title="merge: ${head_ref} -> ${pr_repo%%/*}:${tgt_branch}"
    fi
  fi

  # Build PR body from commit log
  local pr_body
  local formatted_log
  # shellcheck disable=SC2001  # sed required: prepend '- ' to every line; no bash equivalent
  formatted_log=$(echo "${commit_log}" | sed 's/^/- /')

  local branch_line="\`${src_branch}\` -> \`${tgt_branch}\`"
  [[ ${cross_repo} -eq 1 ]] && branch_line="\`${head_ref}\` -> \`${pr_repo%%/*}:${tgt_branch}\`"
  pr_body="## Changes

${formatted_log}

## Branch

${branch_line}"

  # A caller-supplied body replaces the generated one verbatim.
  [[ -n "${body_source}" ]] && pr_body="${body_text}"

  echo "Title: ${pr_title}" | tee -a "$logfile"
  echo "" | tee -a "$logfile"
  echo "Commits:" | tee -a "$logfile"
  echo "${commit_log}" | tee -a "$logfile"

  # In interactive mode, allow title override
  if [[ ${non_interactive} -eq 0 ]] && [[ ${dry_run} -eq 0 ]]; then
    echo ""
    read -rp "PR title [${pr_title}]: " title_input
    if [[ -n "${title_input}" ]]; then
      pr_title="${title_input}"
    fi
  fi

  # Task ids go on last, so they survive both the auto-title and the prompt above.
  local task_id
  for task_id in "${task_ids[@]+"${task_ids[@]}"}"; do
    [[ "${pr_title}" == *"[${task_id}]"* ]] || pr_title="${pr_title} [${task_id}]"
  done
  [[ ${#task_ids[@]} -gt 0 ]] && echo "Title with task id(s): ${pr_title}" | tee -a "$logfile"

  log_section_end "PR CONTENT" "$logfile" "0"
  echo "" | tee -a "$logfile"

  # [4/4] Create PR
  if [[ ${dry_run} -eq 1 ]]; then
    echo "=== DRY RUN -- PR not created ===" | tee -a "$logfile"
    echo "" | tee -a "$logfile"
    echo "Would create:" | tee -a "$logfile"
    [[ -n "${pr_repo}" ]] && echo "  Repo:   ${pr_repo}" | tee -a "$logfile"
    echo "  Title:  ${pr_title}" | tee -a "$logfile"
    echo "  Head:   ${head_ref}" | tee -a "$logfile"
    echo "  Base:   ${tgt_branch}" | tee -a "$logfile"
    echo "  Draft:  $([[ ${draft} -eq 1 ]] && echo yes || echo no)" | tee -a "$logfile"
    case "${body_source}" in
      --body) echo "  Body:   (from --body)" | tee -a "$logfile" ;;
      --body-file) echo "  Body:   (from file ${body_file})" | tee -a "$logfile" ;;
      *) echo "  Body:   (auto-generated from commit log)" | tee -a "$logfile" ;;
    esac
    echo "${pr_body}" | sed 's/^/    /' | tee -a "$logfile"
    echo "" | tee -a "$logfile"
    exit 0
  fi

  log_section_start "CREATE PR" "$logfile"

  local gh_flags=()
  [[ -n "${pr_repo}" ]] && gh_flags+=(--repo "${pr_repo}")
  gh_flags+=(--base "${tgt_branch}")
  gh_flags+=(--head "${head_ref}")
  gh_flags+=(--title "${pr_title}")
  # Body goes on stdin: no command-line length limit, and no MSYS path
  # conversion of a file argument handed to a native gh.exe.
  gh_flags+=(--body-file -)
  [[ ${draft} -eq 1 ]] && gh_flags+=(--draft)

  local pr_url gh_output
  if gh_output=$(gh pr create "${gh_flags[@]}" <<<"${pr_body}" 2>&1 | tee -a "$logfile"); then
    pr_url=$(echo "${gh_output}" | tr -d '\r' | grep -oE 'https://github\.com/[^ ]+' | head -1)
    log_section_end "CREATE PR" "$logfile" "0"
    echo "" | tee -a "$logfile"
    echo "[OK] PR created: ${pr_url:-${gh_output}}" | tee -a "$logfile"
    # Handed to the CI gate (skill/references/ci-verification.md): the PR number avoids guessing it
    # from the current branch, and the head SHA is what the PR's checks must be reported against.
    # A missing line must be loud -- the gate has nothing else to bind to.
    local pr_num="" pushed_sha
    [[ "${pr_url}" =~ /pull/([0-9]+) ]] && pr_num="${BASH_REMATCH[1]}"
    if [[ -n "${pr_num}" ]]; then
      echo "PR number: ${pr_num}" | tee -a "$logfile"
    else
      err_tee "[WARN] Could not parse the PR number from gh's output -- find it with: gh pr list --repo ${pr_repo} --head ${src_branch}"
    fi
    pushed_sha=$(cgw_net_git ls-remote "${CGW_REMOTE}" "refs/heads/${src_branch}" 2>>"$logfile" | awk 'NR==1 {print $1}')
    if [[ -n "${pushed_sha}" ]]; then
      echo "Head SHA: ${pushed_sha}" | tee -a "$logfile"
    else
      err_tee "[WARN] Could not read ${CGW_REMOTE}/${src_branch}'s SHA via git ls-remote -- the CI gate must resolve it itself"
    fi
    # The PR's checks run in the base repo, which verify_ci.sh reads from CGW_REMOTE.
    if [[ ${cross_repo} -eq 1 ]] && [[ -n "${pr_num}" ]]; then
      echo "CI gate: $(cgw_printed_call "${caller_dir}" "${PROJECT_ROOT}" "CGW_REMOTE=$(printf '%q' "${base_remote}") " \
        verify_ci.sh "--pr ${pr_num}${pushed_sha:+ --sha ${pushed_sha}}")" | tee -a "$logfile"
    fi
    echo "" | tee -a "$logfile"
    if [[ ${draft} -eq 0 ]]; then
      echo "PR created and ready for review." | tee -a "$logfile"
    else
      echo "Draft PR created. Mark as Ready for Review when it is ready." | tee -a "$logfile"
    fi
    echo "Full log: $logfile"
    if [[ -n "${pr_num}" ]]; then
      local gate="" review="a review of PR #${pr_num} before the merge"
      # The PR's checks run in the base repo. Print the remote unless the next call uses it both with
      # and without this environment: an override can be gone by then, or still be there.
      local gate_remote="${CGW_REMOTE}"
      [[ ${cross_repo} -eq 1 ]] && gate_remote="${base_remote}"
      [[ "${gate_remote}" == "${CGW_REMOTE}" && "${gate_remote}" == "$(cgw_config_value_without_env CGW_REMOTE)" ]] ||
        gate="CGW_REMOTE=$(printf '%q' "${gate_remote}") "
      gate=$(cgw_printed_call "${caller_dir}" "${PROJECT_ROOT}" "${gate}" verify_ci.sh "--pr ${pr_num}${pushed_sha:+ --sha ${pushed_sha}}")
      if [[ "${CGW_CI_VERIFY:-1}" == "0" ]]; then
        echo "NEXT: (1) ${review}"
      else
        echo "NEXT: (1) CI gate: ${gate} (2) ${review}"
      fi | tee -a "$logfile" || true # the PR is open: a log error is no failure
    fi
  else
    log_section_end "CREATE PR" "$logfile" "1"
    err "PR creation failed -- check log: ${logfile}"
    exit 1
  fi
}

main "$@"
