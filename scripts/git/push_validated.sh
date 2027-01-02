#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# push_validated.sh - Validated git push with safety checks
# Purpose: Push with remote reachability check, behind-remote warning, and force-push protection
# Usage: ./scripts/git/push_validated.sh [OPTIONS]
#
# Globals:
#   SCRIPT_DIR              - Directory containing this script
#   PROJECT_ROOT            - Auto-detected git repo root (set by _config.sh)
#   logfile                 - Set by init_logging
#   CGW_PROTECTED_BRANCHES  - Branches requiring --force confirmation (default: target branch)
# Arguments:
#   --non-interactive   Skip prompts
#   --dry-run           Show what would be pushed without pushing
#   --skip-lint         Skip pre-push lint check
#   --skip-md-lint      Skip markdown lint only in pre-push check
#   --skip-typecheck    Skip typecheck only in pre-push check
#   --pushed-only       Pre-push lint/typecheck the COMMITTED branch (snapshot), not the
#                       working tree; lint scoped to pushed files, typecheck whole-snapshot
#   --worktree          Check the working tree (default; overrides CGW_PUSH_LINT_SCOPE)
#   --no-venv           Forward to check_lint.sh: use system lint tool (no .venv)
#   --force             Allow a force-push. The script sets the lease itself: it pushes with
#                       --force-with-lease=<ref>:<sha>, <sha> being the remote head it just
#                       fetched (an empty lease <ref>: when the branch is not on the remote
#                       yet). It takes no --force-with-lease flag of its own.
#   --branch <name>     Override push target branch (default: current branch)
#   --allow-closed-pr   Skip the merged/closed-PR check (push to a branch whose PR is done)
#   -h, --help          Show help
# Returns:
#   0 on successful push, 1 on failure or safety abort (also: the branch's newest PR is
#   merged or closed and none is open; --dry-run exits 1 when a push would stop there)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_branch_is_protected cgw_confirm cgw_net_git cgw_remote_branch_exists
  cgw_remote_owner_repo cgw_remote_reachable cgw_rev_count cgw_set_non_interactive)
# _NEEDS optional: _cgw_gnu_timeout_available (without it the PR lookup has no time limit).
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match push_validated.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done

init_logging "push_validated"
ensure_no_stale_index_lock || exit 1

# _hint_pushed_only <scope>
#   After a failed worktree-scope lint gate, point at --pushed-only when the
#   working tree has uncommitted changes -- the failure may come from work
#   that is not part of the push. Silent in pushed scope or on a clean tree.
_hint_pushed_only() {
  [[ "${1:-}" == "worktree" ]] || return 0
  [[ -n "$(git status --porcelain 2>/dev/null)" ]] || return 0
  echo "  Note: the working tree has uncommitted changes, and this gate checks them too." | tee -a "$logfile"
  echo "  To check only what is being pushed: --pushed-only (or CGW_PUSH_LINT_SCOPE=pushed)" | tee -a "$logfile"
}

# _pr_repos
#   Echoes, one per line, the github.com owner/repo of each repo that can hold a PR for a
#   branch pushed to CGW_REMOTE: CGW_REMOTE's own repo first, then those of the `origin`
#   and `upstream` remotes (a fork's PR lives in its upstream repo). Duplicates and
#   non-github.com remotes are left out.
_pr_repos() {
  local remote repo seen=" " repos=""
  for remote in "${CGW_REMOTE}" origin upstream; do
    git remote get-url "${remote}" >/dev/null 2>&1 || continue
    repo=$(cgw_remote_owner_repo "${remote}") || continue
    # GitHub owner and repo names are case-insensitive.
    [[ "${seen}" == *" ${repo,,} "* ]] && continue
    seen+="${repo,,} "
    repos+="${repo}"$'\n'
  done
  printf '%s' "${repos}"
}

# _closed_pr_check <branch> <dry_run>
#   Looks up the PRs whose head is <branch> on CGW_REMOTE's repo. Returns 1 (after
#   printing why) when there is no OPEN one and the newest is MERGED or CLOSED: a push
#   then adds commits that no PR will merge. Returns 0 otherwise, also when the lookup
#   cannot run or fails (one warning; a lookup failure never blocks a push). With
#   <dry_run> 1 the refusal is worded as what a real push would do.
_closed_pr_check() {
  local branch="$1" dry_run="${2:-0}"

  # Long-lived branches (those that branch_cleanup.sh never deletes) see many merged PRs and are
  # pushed to again after each one.
  if cgw_branch_is_protected "${branch}" --policy cleanup; then
    echo "[i] Skipped: ${branch} is a long-lived branch" | tee -a "$logfile"
    return 0
  fi
  local head_repo
  if ! head_repo=$(cgw_remote_owner_repo "${CGW_REMOTE}"); then
    echo "[i] Skipped: ${CGW_REMOTE} is not a github.com remote" | tee -a "$logfile"
    return 0
  fi
  if ! command -v gh >/dev/null 2>&1; then
    echo "[!] WARNING: gh CLI not found -- cannot check whether ${branch} has a merged or closed PR; pushing without this check" | tee -a "$logfile"
    return 0
  fi

  # Only PRs whose head is this branch of CGW_REMOTE's repo: `gh pr list --head` matches
  # the branch name alone, so a same-named branch of another fork would also match.
  local owner_lc="${head_repo%%/*}" name_lc="${head_repo#*/}"
  owner_lc="${owner_lc,,}"
  name_lc="${name_lc,,}"
  local jq_expr=".[] | select(((.headRepositoryOwner.login // \"\") | ascii_downcase) == \"${owner_lc}\""
  jq_expr+=" and ((.headRepository.name // \"\") | ascii_downcase) == \"${name_lc}\")"
  # "-" for an absent time: `read` with a tab IFS merges empty fields.
  jq_expr+=" | [.number, .state, (.mergedAt // \"-\"), (.closedAt // \"-\"), .createdAt, .baseRefName, .url] | @tsv"

  # Same time limit as the network git calls (cgw_net_git), when a coreutils timeout exists.
  local limit="${CGW_NET_TIMEOUT:-600}"
  [[ "${limit}" =~ ^[0-9]+$ ]] || limit=600
  local -a wrap=()
  if ((limit > 0)) && declare -F _cgw_gnu_timeout_available >/dev/null && _cgw_gnu_timeout_available; then
    wrap=(timeout "${limit}s")
  fi

  local repo rows="" out rc failed="" number state url
  while IFS= read -r repo; do
    [[ -z "${repo}" ]] && continue
    rc=0
    out=$(${wrap[@]+"${wrap[@]}"} gh pr list --repo "${repo}" --head "${branch}" --state all \
      --limit 50 --json number,state,mergedAt,closedAt,createdAt,baseRefName,url,headRepository,headRepositoryOwner \
      --jq "${jq_expr}" 2>>"$logfile") || rc=$?
    if [[ ${rc} -ne 0 ]]; then
      failed+="${failed:+, }${repo} (gh exit ${rc})"
      continue
    fi
    out="${out//$'\r'/}"
    # An open PR decides it: push, whatever the other repos return. Stop here, so a
    # later lookup that fails (an upstream behind SSO, say) does not print a warning.
    while IFS=$'\t' read -r number state _ _ _ _ url; do
      if [[ "${state}" == "OPEN" ]]; then
        echo "[OK] PR ${number} is open: ${url}" | tee -a "$logfile"
        return 0
      fi
    done <<<"${out}"
    rows+="${out}"$'\n'
  done <<<"$(_pr_repos)"

  if [[ -n "${failed}" ]]; then
    echo "[!] WARNING: PR lookup failed for ${failed} -- pushing without the merged/closed-PR check (gh output: ${logfile})" | tee -a "$logfile"
    return 0
  fi

  # No row here is OPEN: the loop above returned on one.
  local merged_at closed_at created_at base
  local newest_created="" newest_number="" newest_state="" newest_at="" newest_base="" newest_url=""
  while IFS=$'\t' read -r number state merged_at closed_at created_at base url; do
    [[ -z "${number}" ]] && continue
    # ISO 8601 UTC timestamps sort as strings.
    if [[ -z "${newest_created}" || "${created_at}" > "${newest_created}" ]]; then
      newest_created="${created_at}"
      newest_number="${number}"
      newest_state="${state}"
      newest_at="${closed_at}"
      [[ "${merged_at}" != "-" ]] && newest_at="${merged_at}"
      newest_base="${base}"
      newest_url="${url}"
    fi
  done <<<"${rows}"

  if [[ -z "${newest_number}" ]]; then
    echo "[OK] No PR for ${branch} yet" | tee -a "$logfile"
    return 0
  fi

  local verb="closed without a merge"
  [[ "${newest_state}" == "MERGED" ]] && verb="merged"
  local prefix="[FAIL]"
  [[ "${dry_run}" == "1" ]] && prefix="[DRY RUN] A push would stop here:"
  err_tee "${prefix} PR ${newest_number} was ${verb} at ${newest_at}: push to a new branch from ${newest_base:-${CGW_TARGET_BRANCH}} and open a new PR (--allow-closed-pr pushes anyway)"
  err_tee "  ${newest_url}"
  return 1
}

main() {
  local dry_run=0
  local skip_lint=0
  local skip_md_lint=0
  local skip_typecheck=0
  local lint_scope=""
  local no_venv=0
  local force_push=0
  local target_branch=""
  local allow_closed_pr=0

  while [[ $# -gt 0 ]]; do
    case "${1}" in
      --help | -h)
        echo "Usage: ./scripts/git/push_validated.sh [OPTIONS]"
        echo ""
        echo "Push the current branch to origin with safety checks."
        echo ""
        echo "Options:"
        echo "  --non-interactive   Skip all prompts"
        echo "  --dry-run           Show what would be pushed without pushing"
        echo "  --skip-lint         Skip pre-push lint check (all lint, incl. typecheck)"
        echo "  --skip-md-lint      Skip markdown lint only in pre-push check"
        echo "  --skip-typecheck    Skip typecheck only in pre-push check"
        echo "  --pushed-only       Pre-push check the committed branch, not the working tree:"
        echo "                      lint/format/markdown on the pushed files only, typecheck on the"
        echo "                      whole committed snapshot. Uncommitted changes can't block the push"
        echo "  --worktree          Pre-push check the working tree (default; overrides"
        echo "                      CGW_PUSH_LINT_SCOPE=pushed for this run)"
        echo "  --no-venv           Forward to check_lint.sh: use system lint tool (no .venv)"
        echo "  --force             Allow a force-push. The script sets the lease itself: it pushes with"
        echo "                      --force-with-lease=<ref>:<sha>, <sha> being the remote head it just"
        echo "                      fetched (an empty lease <ref>: when the branch is not on the remote"
        echo "                      yet). It takes no --force-with-lease flag of its own."
        echo "  --branch <name>     Override push target branch (default: current branch)"
        echo "  --allow-closed-pr   Push although the branch's newest PR is merged or closed"
        echo "  -h, --help          Show this help"
        echo ""
        echo "Safety checks performed:"
        echo "  - Verifies the configured remote (CGW_REMOTE) is reachable"
        echo "  - Blocks force-push to protected branches without explicit --force"
        echo "  - Warns if local branch is behind remote (may overwrite remote work)"
        echo "  - Refuses a branch whose newest PR is merged or closed with none open (gh lookup;"
        echo "    skipped for long-lived branches, a non-github.com remote, or --allow-closed-pr;"
        echo "    gh missing or failing only warns)"
        echo "  - Optional pre-push lint check"
        echo ""
        echo "Environment:"
        echo "  CGW_NON_INTERACTIVE=1         Same as --non-interactive"
        echo "  CGW_NON_INTERACTIVE=0         Read answers from stdin (piped answers are ignored otherwise)"
        echo "  CGW_REMOTE                    Remote name (default: origin)"
        echo "  CGW_PROTECTED_BRANCHES=<list> Space-separated protected branch names"
        echo "  CGW_PUSH_LINT_SCOPE=<s>       Pre-push lint scope: worktree (default) or pushed"
        echo "  (Also: CLAUDE_GIT_NON_INTERACTIVE, CLAUDE_GIT_NO_VENV)"
        exit 0
        ;;
      --non-interactive)
        cgw_set_non_interactive
        ;;
      --dry-run) dry_run=1 ;;
      --skip-lint) skip_lint=1 ;;
      --skip-md-lint) skip_md_lint=1 ;;
      --skip-typecheck) skip_typecheck=1 ;;
      --pushed-only) lint_scope="pushed" ;;
      --worktree) lint_scope="worktree" ;;
      --no-venv) no_venv=1 ;;
      --force) force_push=1 ;;
      --allow-closed-pr) allow_closed_pr=1 ;;
      --branch)
        target_branch="${2:-}"
        shift
        ;;
      *)
        echo "[ERROR] Unknown flag: $1" >&2
        exit 1
        ;;
    esac
    shift
  done

  [[ "${CGW_SKIP_LINT:-0}" == "1" ]] && skip_lint=1
  [[ "${CGW_SKIP_MD_LINT:-0}" == "1" ]] && skip_md_lint=1
  [[ "${CGW_SKIP_TYPECHECK:-0}" == "1" ]] && skip_typecheck=1
  [[ "${CGW_NO_VENV:-0}" == "1" ]] && no_venv=1

  # CLI flag wins; otherwise CGW_PUSH_LINT_SCOPE; otherwise the working tree.
  # An invalid CGW_PUSH_LINT_SCOPE is already reset to 'worktree' (with a warning)
  # by the _config.sh registry, and the CLI flags only set valid values.
  [[ -z "${lint_scope}" ]] && lint_scope="${CGW_PUSH_LINT_SCOPE:-worktree}"

  if [[ "${CGW_NON_INTERACTIVE:-0}" == "1" ]]; then
    export GIT_TERMINAL_PROMPT="${GIT_TERMINAL_PROMPT:-0}"
  fi

  {
    echo "========================================="
    echo "Push Validated Log"
    echo "========================================="
    echo "Start Time: $(date)"
    echo "Working Directory: ${PROJECT_ROOT}"
  } >"$logfile"

  echo "=== Validated Push ===" | tee -a "$logfile"
  echo "" | tee -a "$logfile"
  echo "Workflow Log: ${logfile}" | tee -a "$logfile"
  echo "" | tee -a "$logfile"

  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  # [1/5] Determine push branch
  log_section_start "BRANCH CHECK" "$logfile"

  local current_branch
  current_branch=$(git branch --show-current)

  if [[ -z "${target_branch}" ]]; then
    target_branch="${current_branch}"
  fi

  if [[ -z "${target_branch}" ]]; then
    err "Cannot determine current branch (detached HEAD?)"
    log_section_end "BRANCH CHECK" "$logfile" "1"
    exit 1
  fi

  echo "Branch to push: ${target_branch}" | tee -a "$logfile"
  echo "Remote: ${CGW_REMOTE}" | tee -a "$logfile"

  # Check force-push protection against configured protected branches
  local is_protected=0
  cgw_branch_is_protected "${target_branch}" --policy push && is_protected=1

  if [[ ${is_protected} -eq 1 ]] && [[ ${force_push} -eq 1 ]]; then
    echo "[!] WARNING: Force-push to protected branch '${target_branch}' requested!" | tee -a "$logfile"
    echo "  This rewrites remote history and affects all collaborators." | tee -a "$logfile"
    if ! cgw_confirm "Type 'FORCE' to confirm force-push to ${target_branch}" --literal-token FORCE --non-interactive abort; then
      echo "  Aborted" | tee -a "$logfile"
      log_section_end "BRANCH CHECK" "$logfile" "1"
      exit 1
    fi
  elif [[ ${is_protected} -eq 1 ]] && [[ ${force_push} -eq 0 ]]; then
    echo "[OK] Pushing to ${target_branch} (normal push)" | tee -a "$logfile"
  fi

  log_section_end "BRANCH CHECK" "$logfile" "0"
  echo "" | tee -a "$logfile"

  # A push to a branch whose PR is already merged or closed adds commits no PR will merge.
  local closed_pr_refusal=0
  log_section_start "PR STATE CHECK" "$logfile"
  if [[ ${allow_closed_pr} -eq 1 ]]; then
    echo "[i] Skipped: --allow-closed-pr" | tee -a "$logfile"
    log_section_end "PR STATE CHECK" "$logfile" "0"
  elif _closed_pr_check "${target_branch}" "${dry_run}"; then
    log_section_end "PR STATE CHECK" "$logfile" "0"
  else
    log_section_end "PR STATE CHECK" "$logfile" "1"
    # A dry run reports the rest of the checks too, then exits 1 below.
    [[ ${dry_run} -eq 1 ]] || exit 1
    closed_pr_refusal=1
  fi
  echo "" | tee -a "$logfile"

  # [2/5] Check remote reachability
  log_section_start "REMOTE CHECK" "$logfile"

  echo "Checking remote ${CGW_REMOTE}..." | tee -a "$logfile"
  if ! cgw_remote_reachable "${CGW_REMOTE}"; then
    err "Remote '${CGW_REMOTE}' is not reachable. Check network/auth."
    log_section_end "REMOTE CHECK" "$logfile" "1"
    exit 1
  fi
  echo "[OK] Remote '${CGW_REMOTE}' is reachable" | tee -a "$logfile"

  # Does the branch already exist on the remote? A brand-new branch has no
  # remote tip to compare against, so [5/5] uses an explicit empty lease
  # instead of a SHA-based one. ls-remote queries the remote directly --
  # unlike the fetch below, it does not depend on the remote's configured
  # fetch refspec covering this branch.
  #
  # cgw_remote_branch_exists returns git ls-remote's raw exit code (0 exists,
  # 2 genuinely absent, anything else -- 128, etc. -- the probe itself
  # failed). cgw_remote_reachable above already caught a dead remote in the
  # common case, so a non-{0,2} code here means a narrower failure (a
  # transient/auth/server error on this specific ref query). Collapsing that
  # into "absent" would silently degrade the force-push lease below, so it
  # must be treated as unknown, not absent.
  local remote_branch_exists=0
  local remote_branch_probe_rc=0
  cgw_remote_branch_exists "${CGW_REMOTE}" "${target_branch}" || remote_branch_probe_rc=$?
  if [[ ${remote_branch_probe_rc} -eq 0 ]]; then
    remote_branch_exists=1
  elif [[ ${remote_branch_probe_rc} -ne 2 ]]; then
    err "Could not determine whether '${target_branch}' exists on ${CGW_REMOTE} (ls-remote exit ${remote_branch_probe_rc} -- probe failed, not confirmed absent)."
    log_section_end "REMOTE CHECK" "$logfile" "1"
    exit 1
  fi

  # Check if local is behind remote. Fetch with an explicit refspec (not just
  # `git fetch <remote> <branch>`, which only guarantees FETCH_HEAD) so
  # refs/remotes/<remote>/<branch> is always written, even when the remote's
  # configured fetch refspec doesn't cover this branch (single-branch clones,
  # narrowed remote.*.fetch -- common in fork/CI setups). The same tracking
  # ref is what the force-push lease in [5/5] is built from.
  local state_known=1
  if [[ ${remote_branch_exists} -eq 1 ]]; then
    if ! cgw_net_git fetch "${CGW_REMOTE}" \
      "+refs/heads/${target_branch}:refs/remotes/${CGW_REMOTE}/${target_branch}" \
      >>"$logfile" 2>&1; then
      echo "[!] WARNING: fetch of ${CGW_REMOTE}/${target_branch} failed -- behind-remote check may use stale data" | tee -a "$logfile"
      state_known=0
    fi
  fi

  local behind="0"
  if [[ ${remote_branch_exists} -eq 1 ]] && [[ ${state_known} -eq 1 ]]; then
    if ! behind=$(cgw_rev_count "${target_branch}" "${CGW_REMOTE}/${target_branch}"); then
      echo "[!] WARNING: cannot determine commits behind ${CGW_REMOTE}/${target_branch} (rev-list failed)" | tee -a "$logfile"
      state_known=0
      behind="0"
    fi
  fi

  if [[ ${remote_branch_exists} -eq 1 ]] && [[ ${state_known} -eq 0 ]]; then
    # Remote state is genuinely unverifiable -- not "diverged as expected from
    # a rebase" (see below), but "we don't know". Confirm even under --force:
    # the lease it would otherwise rely on can't be trusted either.
    echo "  Cannot verify remote state before pushing." | tee -a "$logfile"
    if ! cgw_confirm "Push anyway without a verified remote state?" --non-interactive abort; then
      echo "  Aborted" | tee -a "$logfile"
      log_section_end "REMOTE CHECK" "$logfile" "1"
      exit 1
    fi
  elif [[ "${behind}" -gt 0 ]]; then
    echo "[!] WARNING: Local branch is ${behind} commit(s) behind ${CGW_REMOTE}/${target_branch}" | tee -a "$logfile"
    echo "  A normal push may fail or overwrite remote changes." | tee -a "$logfile"
    echo "  Consider: ./scripts/git/sync_branches.sh" | tee -a "$logfile"
    if [[ ${force_push} -eq 0 ]]; then
      # Under --force this is the expected state after any rebase/amend (old
      # SHAs become unreachable from the rewritten history) -- not a hazard.
      # The force-with-lease guard in [5/5] is what verifies the remote
      # actually still matches what we just fetched.
      if ! cgw_confirm "Continue push anyway?" --non-interactive abort; then
        echo "  Aborted" | tee -a "$logfile"
        log_section_end "REMOTE CHECK" "$logfile" "1"
        exit 1
      fi
    fi
  fi

  log_section_end "REMOTE CHECK" "$logfile" "0"
  echo "" | tee -a "$logfile"

  # [3/5] Optional pre-push lint check
  if [[ ${skip_lint} -eq 0 ]] && [[ -n "${CGW_LINT_CMD}${CGW_FORMAT_CMD}${CGW_MARKDOWNLINT_CMD}${CGW_TYPECHECK_CMD}" ]]; then
    log_section_start "PRE-PUSH LINT CHECK" "$logfile"
    echo "Running pre-push lint check..." | tee -a "$logfile"
    local lint_args=()
    [[ ${skip_md_lint} -eq 1 ]] && lint_args+=("--skip-md-lint")
    [[ ${skip_typecheck} -eq 1 ]] && lint_args+=("--skip-typecheck")
    [[ ${no_venv} -eq 1 ]] && lint_args+=("--no-venv")
    if [[ "${lint_scope}" == "pushed" ]]; then
      # Check what is being published (the committed branch), not whatever else
      # is lying around the working tree. Lint narrows to the pushed files;
      # typecheck stays whole-snapshot (it needs whole-program context).
      # refs/heads/ so a same-named tag cannot shadow the branch being pushed
      lint_args+=("--ref" "refs/heads/${target_branch}")
      if [[ ${remote_branch_exists} -eq 1 && ${state_known} -eq 1 ]]; then
        # refs/remotes/ so a same-named local branch or tag cannot shadow it
        lint_args+=("--base" "refs/remotes/${CGW_REMOTE}/${target_branch}")
      else
        lint_args+=("--unpushed")
      fi
      echo "Checking the committed snapshot of ${target_branch} -- uncommitted changes are not checked" | tee -a "$logfile"
    fi
    local lint_check_status=0
    bash "${SCRIPT_DIR}/check_lint.sh" "${lint_args[@]}" >>"$logfile" 2>&1 || lint_check_status=$?
    if [[ ${lint_check_status} -eq 0 ]]; then
      echo "[OK] Lint check passed" | tee -a "$logfile"
      log_section_end "PRE-PUSH LINT CHECK" "$logfile" "0"
    elif [[ ${lint_check_status} -eq 2 ]]; then
      # Typecheck failures are fatal and never offered the interactive
      # "push anyway?" override -- only the explicit --skip-typecheck /
      # CGW_SKIP_TYPECHECK=1 bypass (checked before check_lint.sh even runs)
      # can let a type error through. This is what makes the gate blocking.
      echo "[!] Typecheck failed" | tee -a "$logfile"
      log_section_end "PRE-PUSH LINT CHECK" "$logfile" "1"
      echo "  Type errors must be fixed by hand -- see log for details" | tee -a "$logfile"
      _hint_pushed_only "${lint_scope}"
      echo "  Bypass: --skip-typecheck (types only) or --skip-lint (all checks)" | tee -a "$logfile"
      exit 1
    elif [[ ${lint_check_status} -eq 3 ]]; then
      # The pushed-snapshot could not be prepared, so NO check ran (including
      # the blocking typecheck). Not a lint verdict -- never offer "push anyway".
      echo "[!] Could not check the pushed snapshot (checks did not run)" | tee -a "$logfile"
      log_section_end "PRE-PUSH LINT CHECK" "$logfile" "1"
      echo "  See log for details: ${logfile}" | tee -a "$logfile"
      echo "  Bypass: --worktree (check the working tree) or --skip-lint (all checks)" | tee -a "$logfile"
      exit 1
    else
      echo "[!] Lint check failed" | tee -a "$logfile"
      log_section_end "PRE-PUSH LINT CHECK" "$logfile" "1"
      echo "  Run ./scripts/git/fix_lint.sh (lint/format/markdown)" | tee -a "$logfile"
      _hint_pushed_only "${lint_scope}"
      echo "  Bypass: --skip-lint (all checks)" | tee -a "$logfile"
      if ! cgw_confirm "Push anyway despite lint errors?" --non-interactive abort; then
        exit 1
      fi
    fi
    echo "" | tee -a "$logfile"
  fi

  # [4/5] Show what will be pushed
  echo "[4/5] Commits to be pushed:" | tee -a "$logfile"
  local ahead
  ahead=$(cgw_rev_count "${CGW_REMOTE}/${target_branch}" "${target_branch}" || echo "unknown")
  echo "  Local ahead of ${CGW_REMOTE}/${target_branch}: ${ahead} commit(s)" | tee -a "$logfile"
  if [[ "${ahead}" != "0" ]] && [[ "${ahead}" != "unknown" ]]; then
    git log "${CGW_REMOTE}/${target_branch}..${target_branch}" --oneline 2>/dev/null | tee -a "$logfile" || true
  fi
  echo "" | tee -a "$logfile"

  if [[ ${dry_run} -eq 1 ]]; then
    echo "=== DRY RUN -- no push performed ===" | tee -a "$logfile"
    if [[ ${closed_pr_refusal} -eq 1 ]]; then
      echo "A push would stop at the PR state check (see above): exit 1" | tee -a "$logfile"
      exit 1
    fi
    echo "Would push: ${target_branch} -> ${CGW_REMOTE}/${target_branch}" | tee -a "$logfile"
    if [[ ${force_push} -eq 1 ]]; then
      if [[ ${remote_branch_exists} -eq 0 ]]; then
        echo "Would use: --force-with-lease=refs/heads/${target_branch}: (explicit empty lease; branch doesn't exist yet on ${CGW_REMOTE} -- still guards against one being created concurrently)" | tee -a "$logfile"
      else
        local dry_lease_sha
        dry_lease_sha=$(git rev-parse --verify --quiet "refs/remotes/${CGW_REMOTE}/${target_branch}" 2>/dev/null) || dry_lease_sha=""
        if [[ -n "${dry_lease_sha}" ]]; then
          echo "Would use: --force-with-lease=refs/heads/${target_branch}:${dry_lease_sha}" | tee -a "$logfile"
        else
          echo "Would use: --force-with-lease (unable to resolve a lease value -- push would fail closed)" | tee -a "$logfile"
        fi
      fi
    fi
    exit 0
  fi

  # [5/5] Execute push
  log_section_start "GIT PUSH" "$logfile"

  local push_flags=()
  push_flags+=("${CGW_REMOTE}" "${target_branch}")
  # First push of a branch: record the upstream so plain `git pull`/`status` work.
  # Only when none is configured -- an existing upstream (even one pointing at a
  # differently named remote branch) is never overwritten.
  local existing_upstream upstream_hint=""
  if existing_upstream=$(git rev-parse --abbrev-ref --symbolic-full-name "${target_branch}@{u}" 2>/dev/null); then
    if [[ "${existing_upstream}" != "${CGW_REMOTE}/${target_branch}" ]]; then
      echo "[i] ${target_branch} tracks ${existing_upstream}, not ${CGW_REMOTE}/${target_branch} -- upstream left unchanged" | tee -a "$logfile"
      # Shown only after the push succeeds: before that ${CGW_REMOTE}/${target_branch}
      # may not exist yet, and --set-upstream-to would fail on it.
      upstream_hint="    If unintended (e.g. a branch created from its base): git branch --set-upstream-to=${CGW_REMOTE}/${target_branch} ${target_branch}"
    fi
  else
    push_flags+=("--set-upstream")
    echo "No upstream configured for ${target_branch} -- setting it to ${CGW_REMOTE}/${target_branch}" | tee -a "$logfile"
  fi
  if [[ ${force_push} -eq 1 ]]; then
    if [[ ${remote_branch_exists} -eq 0 ]]; then
      # Empty <expect> is git's documented syntax for "the ref must not
      # already exist on the remote" -- still a real guard, distinct from
      # pushing with no lease at all: it rejects the push (with "stale info")
      # if the branch was created on the remote between the probe above and
      # this push.
      push_flags+=("--force-with-lease=refs/heads/${target_branch}:")
      echo "Branch does not exist on ${CGW_REMOTE} yet -- using --force-with-lease=refs/heads/${target_branch}: (explicit empty lease; still guards against a branch created concurrently)" | tee -a "$logfile"
    else
      # Bare --force-with-lease derives its expected value from the local
      # remote-tracking ref, resolved via the remote's configured fetch
      # refspec -- NOT by checking whether the ref simply exists. Under a
      # narrowed/single-branch refspec that resolution silently fails and git
      # rejects with "stale info" even when the remote is perfectly in sync
      # (see the REMOTE CHECK fetch above, which populates this same ref via
      # an explicit refspec regardless of what's configured). Passing the
      # lease explicitly is the only form documented to work without relying
      # on that resolution.
      local lease_sha
      lease_sha=$(git rev-parse --verify --quiet "refs/remotes/${CGW_REMOTE}/${target_branch}" 2>/dev/null) || lease_sha=""
      if [[ -z "${lease_sha}" ]]; then
        err_tee "[FAIL] Cannot establish a force-push lease: refs/remotes/${CGW_REMOTE}/${target_branch} is unresolvable even after fetch"
        log_section_end "GIT PUSH" "$logfile" "1"
        exit 1
      fi
      push_flags+=("--force-with-lease=refs/heads/${target_branch}:${lease_sha}")
      echo "Using --force-with-lease=refs/heads/${target_branch}:${lease_sha} (explicit lease; safer than bare --force-with-lease)" | tee -a "$logfile"
    fi
  fi

  if run_git_with_logging "GIT PUSH" "$logfile" push "${push_flags[@]}"; then
    log_section_end "GIT PUSH" "$logfile" "0"
    echo "" | tee -a "$logfile"
    {
      echo "========================================"
      echo "[PUSH SUMMARY]"
      echo "========================================"
    } | tee -a "$logfile"
    echo "[OK] PUSH SUCCESSFUL" | tee -a "$logfile"
    echo "" | tee -a "$logfile"
    echo "  Branch: ${target_branch} -> ${CGW_REMOTE}/${target_branch}" | tee -a "$logfile"
    echo "  Commits pushed: ${ahead}" | tee -a "$logfile"
    [[ -n "${upstream_hint}" ]] && echo "${upstream_hint}" | tee -a "$logfile"
    echo "" | tee -a "$logfile"
    {
      echo ""
      echo "End Time: $(date)"
    } | tee -a "$logfile"
    echo "Full log: $logfile"
  else
    log_section_end "GIT PUSH" "$logfile" "1"
    echo "" | tee -a "$logfile"
    err_tee "[FAIL] Push failed"
    echo "" | tee -a "$logfile"
    echo "Common causes:" | tee -a "$logfile"
    echo "  - Remote has new commits: ./scripts/git/sync_branches.sh" | tee -a "$logfile"
    echo "  - Auth error: check SSH key or token" | tee -a "$logfile"
    echo "  - Branch protection: push may require a PR" | tee -a "$logfile"
    echo "" | tee -a "$logfile"
    echo "Full log: $logfile"
    exit 1
  fi
}

main "$@"
