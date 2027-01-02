#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# verify_ci.sh - Post-push CI gate: wait for the GitHub Actions runs on a pushed commit and
#                report one verdict
# Purpose: Replaces the manual "watch CI after every push" procedure (skill/references/
#          ci-verification.md) with one command. Branch mode judges the workflow runs that a
#          push to <branch> triggered on the pushed commit; PR mode judges the checks on a
#          pull request's head. Prints machine-readable `CI:` lines on stdout, progress on
#          stderr, and maps the outcome to the exit code.
# Usage: ./scripts/git/verify_ci.sh (--branch <name> | --pr <N>) [OPTIONS]
#
# Globals:
#   SCRIPT_DIR                 - Directory containing this script
#   PROJECT_ROOT               - Auto-detected git repo root (set by _config.sh)
#   CGW_REMOTE                 - Remote whose github.com owner/repo is passed to gh as --repo
#   CGW_CI_VERIFY              - 0 disables the gate (exit 3)
#   CGW_CI_TIMEOUT_SECONDS     - Overall deadline for pending runs/checks (default 900)
#   CGW_CI_POLL_INTERVAL       - Seconds between refreshes while runs are pending (default 15)
#   CGW_CI_REQUIRED_WORKFLOWS  - Comma-separated workflow names that must register; --branch
#                                judges only these, --pr every check; empty = every workflow
#   CGW_PR_HEAD_SYNC_SECONDS, CGW_PR_CHECKS_APPEAR_SECONDS, CGW_PR_CHECKS_POLL_SECONDS
#                              - PR-mode head catch-up / checks-appear waits (as merge_pr.sh)
#   logfile                    - Set by init_logging
# Arguments:
#   --branch <name>    Judge the runs triggered by the push to <name> (its remote tip, or --sha)
#   --pr <N>           Judge the checks on PR #N's head (waits for the head to match the pushed branch)
#   --sha <sha>        Commit to judge instead of the remote tip: a full 40-hex SHA is used as-is;
#                      a short SHA, tag or HEAD is resolved with git rev-parse (must be local)
#   --timeout <s>      Override CGW_CI_TIMEOUT_SECONDS
#   --poll <s>         Override CGW_CI_POLL_INTERVAL
#   --non-interactive  Accepted for uniformity; the script never prompts
#   -h, --help         Show help
# Returns:
#   0  green: every judged run/check passed (or was skipped)     -> "CI: green <sha>"
#   1  red: at least one run/check failed, one "CI: red <workflow> <url>" line per failure,
#      then the failure annotations of the failed jobs: "CI: note <job>[, <job>]: <message>"
#   2  unverified: timeout, gh failing mid-watch, PR head lagging or moving, required
#      workflow never registering, no run registering while workflows are active
#      -> "CI: unverified -- <reason>"
#   3  not applicable: CGW_CI_VERIFY=0, no gh/auth, non-GitHub remote, no active workflow, or
#      (--branch, at once) no active workflow runs on a push to the branch and it has no open PR
#      -> "CI: not applicable (<why>)" / "CI: no workflow triggered"
#   4  usage error: bad or missing flag, or a --sha that does not resolve; gh is not called
#      -> "CI: usage error -- <reason>" (plus [ERROR] on stderr)
#
# Prerequisites:
#   gh CLI installed and authenticated (gh auth login); otherwise exit 3

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git/_common.sh
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, which the probes below would read as "not applicable" (exit 3): report unverified.
# _NEEDS optional: cgw_workflow_may_run_on_push (without it the script only waits).
_NEEDS=(_cgw_gnu_timeout_available cgw_active_workflows cgw_default_branch cgw_net_git cgw_pr_view
  cgw_remote_owner_repo cgw_require_gh cgw_set_non_interactive)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "CI: unverified -- scripts/git libraries do not match verify_ci.sh (no ${_fn}); update: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>"
  exit 2
done

# gh --jq filters (gojq built into gh: no external jq needed). Both print raw TSV rows.
# Runs: newest run per workflow+event (reruns replace their predecessor), oldest first.
# `cell` keeps a workflow name in its field: only what splits a row becomes a space, because the
# rest must stay equal to the name in CGW_CI_REQUIRED_WORKFLOWS.
readonly _CI_RUNS_JQ='def cell: gsub("[\\p{Cc}\\p{Zl}\\p{Zp}]+"; " "); group_by([.workflowName, .event]) | map(max_by(.databaseId)) | sort_by(.databaseId) | .[] | "\(.databaseId)\t\(.workflowName | cell)\t\(.event)\t\(.status)\t\(.conclusion)\t\(.url)"'
# PR checks: one row per check with gh's own bucket (pass|fail|pending|skipping|cancel). A check
# of another app than Actions has no workflow and gets `-`: `read` drops an empty field between
# tabs, and the check's own name there could pass for a required workflow.
readonly _CI_CHECKS_JQ='def cell: gsub("[\\p{Cc}\\p{Zl}\\p{Zp}]+"; " "); def line: gsub("[\\s\\p{Z}\\p{Cc}\\p{Cf}]+"; " "); .[] | "\(.bucket)\t\((.workflow // "") | if test("[^\\s\\p{Z}\\p{Cc}\\p{Cf}]") then cell else "-" end)\t\(.name | line)\t\(.link)"'

# Failed jobs of a run: job id, name. The id of a job is also the id of its check run.
# `line` puts a text that a CI job controls on one line: blanks, control and format characters
# become one space. The classes are explicit because `[:cntrl:]` is ASCII only in gojq.
readonly _CI_JOBS_JQ='def line: gsub("[\\s\\p{Z}\\p{Cc}\\p{Cf}]+"; " "); .jobs[] | select(.conclusion != null and (.conclusion | test("^(success|skipped|neutral)$") | not)) | "\(.id)\t\(.name | line)"'
# Failure annotations of a check run, one line each, at most 300 characters. The runner gives its
# own messages the path `.github`: no place.
readonly _CI_NOTES_JQ='def line: gsub("[\\s\\p{Z}\\p{Cc}\\p{Cf}]+"; " "); .[] | select(.annotation_level == "failure" and ((.message // "") | test("[^\\s\\p{Z}\\p{Cc}\\p{Cf}]"))) | (if (.path // "") == "" or .path == ".github" then "" elif .start_line then "\(.path):\(.start_line) " else "\(.path) " end) + (if (.title // "") == "" then "" else "\(.title): " end) + .message | line | .[0:300]'

# Virtual clock: every wait advances it by the requested seconds, deadlines compare against
# it, and the real sleep can be shortened (CGW_CI_TEST_SLEEP=0 in tests) without changing
# how many polls a deadline allows.
_ci_clock=0

# _ci_sleep <seconds>
_ci_sleep() {
  local n="${1}" step
  step=$((n > 0 ? n : 1))
  _ci_clock=$((_ci_clock + step))
  local real="${CGW_CI_TEST_SLEEP:-${n}}"
  [[ "${real}" =~ ^[0-9]+$ && ${real} -gt 0 ]] && sleep "${real}"
  return 0
}

# _ci_note <text>  -- progress: stderr + log (stdout is reserved for CI: lines)
_ci_note() {
  echo "$*" | tee -a "${logfile}" >&2
}

# _ci_out <text>   -- a verdict line: stdout + log
_ci_out() {
  echo "$*" | tee -a "${logfile}"
}

# _ci_usage <reason> -- a usage error: [ERROR] on stderr, a "CI: usage error" line on stdout
# (seen even when the caller drops stderr), exit 4. Exit 1 is reserved for "CI red".
_ci_usage() {
  err "$*"
  echo "CI: usage error -- $*"
  [[ -n "${logfile:-}" ]] && echo "CI: usage error -- $*" >>"${logfile}"
  exit 4
}

# _pr_view <number> <json-field> <jq-expr> -- cgw_pr_view (_common.sh) against this repo
_pr_view() {
  cgw_pr_view "${ci_repo}" "$@"
}

# _ci_list_runs <sha> <branch> -- TSV rows id, workflow, event, status, conclusion, url
_ci_list_runs() {
  gh run list --repo "${ci_repo}" --commit "${1}" --branch "${2}" --limit 50 \
    --json databaseId,workflowName,event,status,conclusion,url --jq "${_CI_RUNS_JQ}" 2>>"${logfile}" | tr -d '\r'
}

# _ci_list_checks <pr> -- TSV rows bucket, workflow, name, link
#   gh fails with "no checks reported on the '<branch>' branch" (even with --json) until the
#   first check of a fresh head registers. That is "no rows yet", not a failed query: return
#   0 with no output, so the caller's appear-wait (CGW_PR_CHECKS_APPEAR_SECONDS) handles it,
#   as merge_pr.sh does. Any other failure still returns non-zero.
_ci_list_checks() {
  local errf out rc=0
  errf=$(mktemp) || return 1
  out=$(gh pr checks "${1}" --repo "${ci_repo}" --json bucket,workflow,name,link --jq "${_CI_CHECKS_JQ}" 2>"${errf}") || rc=$?
  cat "${errf}" >>"${logfile}" 2>/dev/null
  if [[ ${rc} -ne 0 ]] && grep -q "no checks reported" "${errf}" 2>/dev/null; then
    rc=0
    out=""
  fi
  rm -f "${errf}"
  [[ -n "${out}" ]] && printf '%s\n' "${out}" | tr -d '\r'
  return "${rc}"
}

# _ci_active_workflows -- names of the repo's active workflows, one per line
_ci_active_workflows() {
  cgw_active_workflows "${ci_repo}" "${logfile}"
}

# _ci_no_runs <what> -- nothing registered: exit 3 when the repo has no active workflow,
# else exit 2 (CI exists but nothing ran for this commit, or the workflow list could not
# be read, so it is not known whether CI exists).
_ci_no_runs() {
  local what="${1}" active
  if ! active=$(_ci_active_workflows); then
    _ci_note "The workflow list of ${ci_repo} could not be read"
  elif [[ -z "${active}" ]]; then
    _ci_out "CI: no workflow triggered (no active workflow in ${ci_repo})"
    return 3
  else
    _ci_note "Active workflows: $(echo "${active}" | paste -sd ',' -)"
  fi
  _ci_out "CI: unverified -- ${what}"
  return 2
}

# _ci_no_trigger_for_push <branch> -- 0 only when it is certain that the push starts no run,
# so the registration wait can be skipped. All of these hold:
#   - the ref is a branch, not the default branch, and no required workflow is set;
#   - the only workflows that GitHub runs itself (path `dynamic/...`, no YAML) are Dependabot
#     updates and the Copilot reviewer, which do not start on a branch push. Any other one
#     (CodeQL default setup, Pages, dependency submission) keeps the wait;
#   - `.github/workflows` on <branch> has workflow files, and the YAML of each one shows that a
#     push to <branch> does not start it. The files of the branch are read, not the repo's
#     list of workflows: a workflow that the branch adds is in no list yet;
#   - <branch> is the head of no open PR (a pull_request workflow reports on that head);
#   - the repo is not a fork: a PR from a fork lives in the upstream repo, where the
#     PR list of this repo does not show it.
# Any doubt (gh failed, a YAML form the reader does not know) returns 1.
_ci_no_trigger_for_push() {
  local branch="${1}" dynamic path files file fork open rc
  [[ "${ci_ref_is_branch}" -eq 1 && -z "${ci_required}" ]] || return 1
  [[ "${branch}" != "$(cgw_default_branch)" ]] || return 1
  dynamic=$(gh workflow list --repo "${ci_repo}" --limit 1000 --json path,state \
    --jq '.[] | select(.state == "active") | .path | select(startswith("dynamic/"))' 2>>"${logfile}" | tr -d '\r') || return 1
  while IFS= read -r path; do
    case "${path}" in
      "" | dynamic/dependabot/* | dynamic/agents/copilot*) ;;
      *) return 1 ;;
    esac
  done <<<"${dynamic}"
  files=$(gh api -X GET "repos/${ci_repo}/contents/.github/workflows" -f "ref=${branch}" \
    --jq '.[] | select(.type == "file") | .name | select(test("\\.ya?ml$"))' 2>>"${logfile}" | tr -d '\r') || return 1
  [[ -n "${files}" ]] || return 1
  while IFS= read -r file; do
    [[ -z "${file}" ]] && continue
    rc=0
    cgw_workflow_may_run_on_push "${ci_repo}" "${file}" "${branch}" "${logfile}" || rc=$?
    [[ "${rc}" -eq 1 ]] || return 1 # only an explicit "cannot run" (1) skips the wait; 127 does not
  done <<<"${files}"
  fork=$(gh api "repos/${ci_repo}" --jq '.fork' 2>>"${logfile}" | tr -d '\r') || return 1
  [[ "${fork}" == "false" ]] || return 1
  open=$(gh pr list --repo "${ci_repo}" --head "${branch}" --state open --json number --jq 'length' 2>>"${logfile}" | tr -d '\r') || return 1
  [[ "${open}" == "0" ]]
}

# _ci_required_missing <runs-tsv> -- echoes the required workflow names absent from the rows
_ci_required_missing() {
  local rows="${1}" name present
  [[ -z "${ci_required}" ]] && return 0
  present=$(printf '%s\n' "${rows}" | awk -F'\t' '{print $2}')
  while IFS= read -r name; do
    [[ -z "${name}" ]] && continue
    grep -qxF -- "${name}" <<<"${present}" || echo "${name}"
  done <<<"${ci_required}"
}

# _ci_judged <runs-tsv> -- the rows to judge: all, or only the required workflows when set
_ci_judged() {
  local rows="${1}" row name
  [[ -z "${ci_required}" ]] && {
    printf '%s\n' "${rows}"
    return 0
  }
  while IFS= read -r row; do
    [[ -z "${row}" ]] && continue
    name=$(printf '%s' "${row}" | awk -F'\t' '{print $2}')
    grep -qxF -- "${name}" <<<"${ci_required}" && printf '%s\n' "${row}"
  done <<<"${rows}"
}

# _ci_run_state <status> <conclusion> -- green | red | pending | unknown
_ci_run_state() {
  local status="${1}" conclusion="${2}"
  if [[ "${status}" != "completed" ]]; then
    echo pending
    return 0
  fi
  case "${conclusion}" in
    success | skipped | neutral) echo green ;;
    failure | cancelled | timed_out | startup_failure | action_required) echo red ;;
    *) echo unknown ;;
  esac
}

# _ci_check_state <bucket> -- green | red | pending | unknown
_ci_check_state() {
  case "${1}" in
    pass | skipping) echo green ;;
    fail | cancel) echo red ;;
    pending) echo pending ;;
    *) echo unknown ;;
  esac
}

# _ci_note_api <path> <jq filter> -- gh api for the notes, all pages, 15 s at most where GNU timeout
# exists: the verdict is known by now, and must not wait for a call that never answers. As in
# cgw_net_git, an interactive run needs --foreground so that Ctrl-C reaches gh.
_ci_note_api() {
  local -a limit=()
  if _cgw_gnu_timeout_available; then
    limit=(timeout)
    [[ "${CGW_NON_INTERACTIVE:-0}" == "1" ]] || limit+=(--foreground)
    limit+=(-k 5 15)
  fi
  ${limit[@]+"${limit[@]}"} gh api --paginate "repos/${ci_repo}/${1}?per_page=100" --jq "${2}" \
    2>>"${logfile}" </dev/null | tr -d '\r'
}

# _ci_red_notes -- print why the failed jobs failed, from their annotations: a job that GitHub
# never started (a spending limit) has no log, only an annotation. Reads the caller's red_refs,
# one entry per failed run or check: "run:<run id>" or "job:<job id><TAB><name>". Jobs with the
# same message share one line. Limits: 20 jobs, 10 messages, 5 names per message; a limit that cut
# something says so in a "CI: note (...)" line. A failed read is a note on stderr and never changes
# the verdict; a read that timed out (124, or 137 when gh had to be killed) ends the reading.
_ci_red_notes() {
  local ref jobs id name notes text rows="" count=0 line cut="" rc
  [[ ${#red_refs[@]} -gt 0 ]] || return 0
  for ref in "${red_refs[@]}"; do
    if [[ "${ref}" == run:* ]]; then
      rc=0
      jobs=$(_ci_note_api "actions/runs/${ref#run:}/jobs" "${_CI_JOBS_JQ}") || rc=$?
      if [[ ${rc} -ne 0 ]]; then
        _ci_note "The failed jobs of run #${ref#run:} could not be read (see ${logfile})"
        [[ ${rc} -eq 124 || ${rc} -eq 137 ]] && break
        continue
      fi
    else
      jobs="${ref#job:}"
    fi
    while IFS=$'\t' read -r id name; do
      [[ "${id}" =~ ^[0-9]+$ ]] || continue
      count=$((count + 1))
      if [[ ${count} -gt 20 ]]; then
        cut="CI: note (only the first 20 failed jobs were read)"
        break 2
      fi
      rc=0
      notes=$(_ci_note_api "check-runs/${id}/annotations" "${_CI_NOTES_JQ}") || rc=$?
      if [[ ${rc} -ne 0 ]]; then
        _ci_note "The annotations of job ${name} could not be read (see ${logfile})"
        [[ ${rc} -eq 124 || ${rc} -eq 137 ]] && break 2
        continue
      fi
      while IFS= read -r text; do
        [[ -n "${text}" ]] && rows+="${name}"$'\t'"${text}"$'\n'
      done <<<"${notes}"
    done <<<"${jobs}"
  done
  while IFS= read -r line; do
    [[ -n "${line}" ]] && _ci_out "${line}"
  done < <(printf '%s' "${rows}" | awk -F'\t' '
    ($2 SUBSEP $1) in seen { next }
    { seen[$2, $1] = 1
      if (!($2 in jobs)) { text[++n] = $2; jobs[$2] = $1 }
      else if (names[$2] < 5) jobs[$2] = jobs[$2] ", " $1
      names[$2]++ }
    END {
      for (i = 1; i <= n && i <= 10; i++) {
        t = text[i]
        printf "CI: note %s%s: %s\n", jobs[t], (names[t] > 5 ? " and " names[t] - 5 " more" : ""), t
      }
      if (n > 10) printf "CI: note (%d more messages: open the run)\n", n - 10
    }')
  [[ -n "${cut}" ]] && _ci_out "${cut}"
  return 0
}

# _ci_settle <section> <green-sha> <noun> <where> -- one verdict round over the rows the
# caller just parsed into red_lines / red_refs / pending / unknown_line (its locals, visible here
# through bash's dynamic scoping, as are its timeout and poll). On a verdict it prints
# the CI: line, closes the log section and returns 0 green, 1 red or 2 unverified; while
# something is still pending and the deadline holds it notes the wait, sleeps one poll
# interval and returns 10, so the caller re-lists and calls again.
_ci_settle() {
  local section="${1}" green_sha="${2}" noun="${3}" where="${4}" line
  if [[ ${#red_lines[@]} -gt 0 ]]; then
    for line in "${red_lines[@]}"; do _ci_out "${line}"; done
    _ci_red_notes
    log_section_end "${section}" "${logfile}" "1" >&2
    return 1
  fi
  if [[ -n "${unknown_line}" ]]; then
    _ci_out "CI: unverified -- ${unknown_line}"
    log_section_end "${section}" "${logfile}" "1" >&2
    return 2
  fi
  if [[ ${pending} -eq 0 ]]; then
    _ci_out "CI: green ${green_sha}"
    log_section_end "${section}" "${logfile}" "0" >&2
    return 0
  fi
  if [[ ${_ci_clock} -ge ${timeout} ]]; then
    _ci_out "CI: unverified -- timed out after ${_ci_clock}s with ${pending} ${noun} still pending on ${where}"
    log_section_end "${section}" "${logfile}" "1" >&2
    return 2
  fi
  _ci_note "${pending} ${noun} pending on ${where} (${_ci_clock}/${timeout}s)"
  _ci_sleep "${poll}"
  return 10
}

# _ci_branch_mode <branch> <sha>
_ci_branch_mode() {
  local branch="${1}" sha="${2}"
  local timeout="${CGW_CI_TIMEOUT_SECONDS:-900}" poll="${CGW_CI_POLL_INTERVAL:-15}"
  local rows waited=0

  # (1) Registration: GitHub needs a few seconds after a push before runs are listable.
  log_section_start "REGISTRATION" "${logfile}" >&2
  rows=$(_ci_list_runs "${sha}" "${branch}") || {
    _ci_out "CI: unverified -- gh run list failed for ${ci_repo} (see ${logfile})"
    return 2
  }
  if [[ -z "${rows}" ]] && _ci_no_trigger_for_push "${branch}"; then
    _ci_out "CI: no workflow triggered (no active workflow runs on a push to ${branch})"
    return 3
  fi
  while [[ -z "${rows}" && ${waited} -lt 30 ]]; do
    _ci_note "No run on ${sha:0:7} yet -- waiting for GitHub to register the push (${waited}/30s)"
    _ci_sleep 3
    waited=$((waited + 3))
    rows=$(_ci_list_runs "${sha}" "${branch}") || {
      _ci_out "CI: unverified -- gh run list failed for ${ci_repo} (see ${logfile})"
      return 2
    }
  done
  if [[ -z "${rows}" ]]; then
    _ci_no_runs "no run registered on ${sha:0:7} (${branch}) within ${waited}s"
    return $?
  fi

  # Settle: several workflows register independently, so wait until the set of run ids is
  # unchanged for 10s and every required workflow is present (cap 60s).
  local ids prev_ids stable=0 settle=0 missing
  prev_ids=$(printf '%s\n' "${rows}" | awk -F'\t' '{print $1}' | sort | paste -sd ',' -)
  missing=$(_ci_required_missing "${rows}")
  while [[ ${stable} -lt 10 || -n "${missing}" ]]; do
    if [[ ${settle} -ge 60 ]]; then
      if [[ -n "${missing}" ]]; then
        _ci_out "CI: unverified -- required workflow(s) not registered on ${sha:0:7}: $(echo "${missing}" | paste -sd ',' -)"
        return 2
      fi
      break
    fi
    _ci_sleep 3
    settle=$((settle + 3))
    rows=$(_ci_list_runs "${sha}" "${branch}") || {
      _ci_out "CI: unverified -- gh run list failed for ${ci_repo} (see ${logfile})"
      return 2
    }
    ids=$(printf '%s\n' "${rows}" | awk -F'\t' '{print $1}' | sort | paste -sd ',' -)
    if [[ "${ids}" == "${prev_ids}" ]]; then
      stable=$((stable + 3))
    else
      stable=0
      prev_ids="${ids}"
    fi
    missing=$(_ci_required_missing "${rows}")
  done
  _ci_note "Runs on ${sha:0:7}:"
  printf '%s\n' "${rows}" | awk -F'\t' '{printf "  #%s %s (%s) %s %s\n", $1, $2, $3, $4, $5}' | tee -a "${logfile}" >&2
  log_section_end "REGISTRATION" "${logfile}" "0" >&2

  # (2) Watch: re-list until every judged run completed; the first red verdict stops.
  log_section_start "WATCH" "${logfile}" >&2
  local judged id name event status conclusion url state rc
  local -a red_lines red_refs
  local pending unknown_line
  while :; do
    judged=$(_ci_judged "${rows}")
    if [[ -z "${judged}" ]]; then
      _ci_out "CI: unverified -- runs on ${sha:0:7} disappeared mid-watch"
      log_section_end "WATCH" "${logfile}" "1" >&2
      return 2
    fi
    red_lines=()
    red_refs=()
    pending=0
    unknown_line=""
    while IFS=$'\t' read -r id name event status conclusion url; do
      [[ -z "${id}" ]] && continue
      state=$(_ci_run_state "${status}" "${conclusion}")
      case "${state}" in
        red)
          red_lines+=("CI: red ${name} ${url}")
          red_refs+=("run:${id}")
          ;;
        pending) pending=$((pending + 1)) ;;
        unknown) [[ -z "${unknown_line}" ]] && unknown_line="run #${id} ${name} (${event}) concluded '${conclusion}'" ;;
      esac
    done <<<"${judged}"
    _ci_settle "WATCH" "${sha}" "run(s)" "${sha:0:7}"
    rc=$?
    [[ ${rc} -ne 10 ]] && return "${rc}"
    rows=$(_ci_list_runs "${sha}" "${branch}") || {
      _ci_out "CI: unverified -- gh run list failed for ${ci_repo} (see ${logfile})"
      log_section_end "WATCH" "${logfile}" "1" >&2
      return 2
    }
  done
}

# _ci_pr_mode <pr-number> <sha-or-empty>
_ci_pr_mode() {
  local pr="${1}" want_sha="${2}"
  local timeout="${CGW_CI_TIMEOUT_SECONDS:-900}" poll="${CGW_CI_POLL_INTERVAL:-15}"
  local head_poll="${CGW_PR_CHECKS_POLL_SECONDS:-5}"
  local sync_max="${CGW_PR_HEAD_SYNC_SECONDS:-60}"
  local appear_max="${CGW_PR_CHECKS_APPEAR_SECONDS:-90}"

  # (1) Head sync: checks carry no SHA, so the PR head must be the commit that was pushed.
  log_section_start "PR HEAD" "${logfile}" >&2
  local head_branch head_sha is_cross expected_sha=""
  head_branch=$(_pr_view "${pr}" headRefName .headRefName) || head_branch=""
  head_sha=$(_pr_view "${pr}" headRefOid .headRefOid) || head_sha=""
  if [[ -z "${head_branch}" || ! "${head_sha}" =~ ^[0-9a-f]{40}$ ]]; then
    _ci_out "CI: unverified -- could not read PR #${pr} from ${ci_repo} (does it exist?)"
    log_section_end "PR HEAD" "${logfile}" "1" >&2
    return 2
  fi
  if [[ -n "${want_sha}" ]]; then
    expected_sha="${want_sha}"
  else
    is_cross=$(_pr_view "${pr}" isCrossRepository .isCrossRepository) || is_cross=""
    if [[ "${is_cross}" != "true" ]]; then
      expected_sha=$(cgw_net_git ls-remote "${CGW_REMOTE}" "refs/heads/${head_branch}" 2>>"${logfile}" | awk 'NR==1 {print $1}')
      [[ -z "${expected_sha}" ]] && _ci_note "Could not read ${CGW_REMOTE}/${head_branch}'s tip; judging the head GitHub reports (pass --sha to bind it)"
    fi
  fi
  local waited=0
  while [[ -n "${expected_sha}" && "${head_sha}" != "${expected_sha}" ]]; do
    if [[ ${waited} -ge ${sync_max} ]]; then
      _ci_out "CI: unverified -- PR #${pr} head ${head_sha:0:7} has not caught up with pushed ${expected_sha:0:7} after ${waited}s; rerun in a moment"
      log_section_end "PR HEAD" "${logfile}" "1" >&2
      return 2
    fi
    _ci_note "PR #${pr} head ${head_sha:0:7} != pushed ${expected_sha:0:7} -- waiting for GitHub (${waited}/${sync_max}s)"
    _ci_sleep "${head_poll}"
    waited=$((waited + (head_poll > 0 ? head_poll : 1)))
    head_sha=$(_pr_view "${pr}" headRefOid .headRefOid) || head_sha=""
    if [[ ! "${head_sha}" =~ ^[0-9a-f]{40}$ ]]; then
      _ci_out "CI: unverified -- could not re-read PR #${pr}'s head commit"
      log_section_end "PR HEAD" "${logfile}" "1" >&2
      return 2
    fi
  done
  _ci_note "PR #${pr} (${head_branch}) head ${head_sha}"
  log_section_end "PR HEAD" "${logfile}" "0" >&2

  # (2) Checks must appear on that head.
  log_section_start "PR CHECKS" "${logfile}" >&2
  local rows
  rows=$(_ci_list_checks "${pr}") || {
    _ci_out "CI: unverified -- gh pr checks failed for PR #${pr} (see ${logfile})"
    log_section_end "PR CHECKS" "${logfile}" "1" >&2
    return 2
  }
  waited=0
  while [[ -z "${rows}" && ${waited} -lt ${appear_max} ]]; do
    _ci_note "No checks on PR #${pr} head ${head_sha:0:7} yet -- waiting for CI to register (${waited}/${appear_max}s)"
    _ci_sleep "${head_poll}"
    waited=$((waited + (head_poll > 0 ? head_poll : 1)))
    rows=$(_ci_list_checks "${pr}") || {
      _ci_out "CI: unverified -- gh pr checks failed for PR #${pr} (see ${logfile})"
      log_section_end "PR CHECKS" "${logfile}" "1" >&2
      return 2
    }
  done
  if [[ -z "${rows}" ]]; then
    _ci_no_runs "no check registered on PR #${pr} head ${head_sha:0:7} within ${waited}s"
    local rc=$?
    log_section_end "PR CHECKS" "${logfile}" "$((rc == 3 ? 0 : 1))" >&2
    return "${rc}"
  fi

  # (2b) Settle, as branch mode does: workflows register their checks independently, and a
  # fast one can finish before a slow one shows any check. Judging the first set alone gave
  # a false green (PR 120: docs green, tests not yet registered). Wait until the set of
  # checks is unchanged for 10s and every required workflow is present (cap 60s). All
  # checks are still judged below, required or not: dropping some could only hide a red.
  local keys prev_keys stable=0 settle=0 missing
  prev_keys=$(printf '%s\n' "${rows}" | awk -F'\t' '{print $2 "/" $3}' | sort | paste -sd ',' -)
  missing=$(_ci_required_missing "${rows}")
  while [[ ${stable} -lt 10 || -n "${missing}" ]]; do
    if [[ ${settle} -ge 60 ]]; then
      if [[ -n "${missing}" ]]; then
        _ci_out "CI: unverified -- required workflow(s) not registered on PR #${pr} head ${head_sha:0:7}: $(echo "${missing}" | paste -sd ',' -)"
        log_section_end "PR CHECKS" "${logfile}" "1" >&2
        return 2
      fi
      break
    fi
    _ci_sleep 3
    settle=$((settle + 3))
    rows=$(_ci_list_checks "${pr}") || {
      _ci_out "CI: unverified -- gh pr checks failed for PR #${pr} (see ${logfile})"
      log_section_end "PR CHECKS" "${logfile}" "1" >&2
      return 2
    }
    # gh pr checks reads the PR's current head, whatever it is: confirm after each read
    # that the head is still the commit under test, and that its checks are still there.
    _ci_pr_rows_valid "${pr}" "${head_sha}" || return 2
    keys=$(printf '%s\n' "${rows}" | awk -F'\t' '{print $2 "/" $3}' | sort | paste -sd ',' -)
    if [[ "${keys}" == "${prev_keys}" ]]; then
      stable=$((stable + 3))
    else
      stable=0
      prev_keys="${keys}"
    fi
    missing=$(_ci_required_missing "${rows}")
  done

  # (3) Poll until nothing is pending, re-reading the head each round (a push mid-wait
  # invalidates the verdict).
  local bucket workflow name link state pending rc
  local -a red_lines red_refs
  local unknown_line
  while :; do
    red_lines=()
    red_refs=()
    pending=0
    unknown_line=""
    while IFS=$'\t' read -r bucket workflow name link; do
      [[ -z "${bucket}" ]] && continue
      state=$(_ci_check_state "${bucket}")
      case "${state}" in
        red)
          [[ "${workflow}" == "-" ]] && workflow="${name}"
          red_lines+=("CI: red ${workflow} ${link}")
          # A check of another app than Actions has no job link, and no note.
          [[ "${link}" =~ /actions/runs/[0-9]+/job/([0-9]+) ]] && red_refs+=("job:${BASH_REMATCH[1]}"$'\t'"${name}")
          ;;
        pending) pending=$((pending + 1)) ;;
        unknown) [[ -z "${unknown_line}" ]] && unknown_line="check '${name}' is in bucket '${bucket}'" ;;
      esac
    done <<<"${rows}"
    _ci_settle "PR CHECKS" "${head_sha}" "check(s)" "PR #${pr}"
    rc=$?
    [[ ${rc} -ne 10 ]] && return "${rc}"
    # Read first, then confirm the head: rows read before a push could otherwise pass for
    # the old head.
    rows=$(_ci_list_checks "${pr}") || {
      _ci_out "CI: unverified -- gh pr checks failed for PR #${pr} (see ${logfile})"
      log_section_end "PR CHECKS" "${logfile}" "1" >&2
      return 2
    }
    _ci_pr_rows_valid "${pr}" "${head_sha}" || return 2
  done
}

# _ci_pr_rows_valid <pr> <head_sha> -- after a read of the checks into ${rows}: 0 when the PR
# head is still <head_sha> and ${rows} is not empty, else print the unverified verdict and
# return 2. An empty list after checks were seen means "no checks reported", which a new
# head gives; judging it would print green with nothing judged.
_ci_pr_rows_valid() {
  local pr="${1}" head_sha="${2}" head_now
  head_now=$(_pr_view "${pr}" headRefOid .headRefOid) || head_now=""
  if [[ "${head_now}" != "${head_sha}" ]]; then
    _ci_out "CI: unverified -- PR #${pr} head moved to ${head_now}; rerun with --sha ${head_now}"
    log_section_end "PR CHECKS" "${logfile}" "1" >&2
    return 2
  fi
  if [[ -z "${rows}" ]]; then
    _ci_out "CI: unverified -- checks on PR #${pr} head ${head_sha:0:7} disappeared"
    log_section_end "PR CHECKS" "${logfile}" "1" >&2
    return 2
  fi
  return 0
}

main() {
  local branch="" pr="" sha="" timeout="" poll=""

  while [[ ${#} -gt 0 ]]; do
    case "${1}" in
      --help | -h)
        echo "Usage: ./scripts/git/verify_ci.sh (--branch <name> | --pr <N>) [OPTIONS]"
        echo ""
        echo "Post-push CI gate: wait for the GitHub Actions runs on a pushed commit and report"
        echo "one verdict. stdout carries only 'CI:' lines; progress goes to stderr."
        echo ""
        echo "Options:"
        echo "  --branch <name>    Judge the runs triggered by the push to <name> (its remote tip)"
        echo "  --pr <N>           Judge the checks on PR #N's head (waits for the head to match"
        echo "                     the pushed branch, then for checks to appear and settle)"
        echo "  --sha <sha>        Commit to judge instead of the remote tip: a full 40-hex SHA is"
        echo "                     used as-is; a short SHA, tag or HEAD must resolve locally"
        echo "  --timeout <s>      Override CGW_CI_TIMEOUT_SECONDS (default 900)"
        echo "  --poll <s>         Override CGW_CI_POLL_INTERVAL (default 15)"
        echo "  --non-interactive  Accepted for uniformity (the script never prompts)"
        echo "  -h, --help         Show this help"
        echo ""
        echo "Exit codes:"
        echo "  0  green           every judged run/check passed      -> CI: green <sha>"
        echo "  1  red             at least one failed                 -> CI: red <workflow> <url> (per failure)"
        echo "                     then the reason from the failed jobs   -> CI: note <job>: <message>"
        echo "  2  unverified      timeout, gh failing, PR head lagging/moved, required workflow"
        echo "                     missing, nothing ran while workflows are active -> CI: unverified -- <reason>"
        echo "  3  not applicable  CGW_CI_VERIFY=0, no gh/auth, non-GitHub remote, no active workflow,"
        echo "                     or no active workflow runs on a push to the branch (no open PR)"
        echo "                     -> CI: not applicable (<why>)"
        echo "  4  usage error     bad/missing flag, or --sha does not resolve (gh not called)"
        echo "                     -> CI: usage error -- <reason>"
        echo ""
        echo "Examples:"
        echo "  ./scripts/git/verify_ci.sh --branch development"
        echo "  ./scripts/git/verify_ci.sh --pr 42"
        echo "  ./scripts/git/verify_ci.sh --branch main --sha v1.2.0"
        echo ""
        echo "Notes:"
        echo "  Config: CGW_CI_VERIFY, CGW_CI_TIMEOUT_SECONDS, CGW_CI_POLL_INTERVAL,"
        echo "  CGW_CI_REQUIRED_WORKFLOWS (comma-separated names: all must register; --branch judges"
        echo "  only these, --pr still judges every check on the PR). PR mode also honours CGW_PR_HEAD_SYNC_SECONDS, CGW_PR_CHECKS_APPEAR_SECONDS"
        echo "  and CGW_PR_CHECKS_POLL_SECONDS (as merge_pr.sh)."
        echo "  The default timeout exceeds a 10-minute tool cap: run it in the background when driven"
        echo "  by an agent, or pass --timeout."
        echo ""
        echo "Prerequisites:"
        echo "  gh CLI installed and authenticated (gh auth login); otherwise exit 3"
        exit 0
        ;;
      --branch)
        branch="${2:-}"
        [[ -z "${branch}" ]] && _ci_usage "--branch requires a branch name"
        shift
        ;;
      --pr)
        pr="${2:-}"
        [[ "${pr}" =~ ^[0-9]+$ ]] || _ci_usage "--pr requires a PR number"
        shift
        ;;
      --sha)
        sha="${2:-}"
        [[ -z "${sha}" ]] && _ci_usage "--sha requires a commit (40-hex SHA, short SHA, tag or HEAD)"
        shift
        ;;
      --timeout)
        timeout="${2:-}"
        [[ "${timeout}" =~ ^[0-9]+$ ]] || _ci_usage "--timeout requires a number of seconds"
        shift
        ;;
      --poll)
        poll="${2:-}"
        [[ "${poll}" =~ ^[0-9]+$ ]] || _ci_usage "--poll requires a number of seconds"
        shift
        ;;
      --non-interactive) cgw_set_non_interactive ;;
      -*) _ci_usage "Unknown flag: ${1}" ;;
      *) _ci_usage "Unexpected argument: ${1}" ;;
    esac
    shift
  done

  if [[ -n "${branch}" && -n "${pr}" ]]; then
    _ci_usage "--branch and --pr are mutually exclusive"
  fi
  if [[ -z "${branch}" && -z "${pr}" ]]; then
    _ci_usage "One of --branch <name> or --pr <N> is required"
  fi
  [[ -n "${timeout}" ]] && CGW_CI_TIMEOUT_SECONDS="${timeout}"
  [[ -n "${poll}" ]] && CGW_CI_POLL_INTERVAL="${poll}"

  init_logging "verify_ci"
  {
    echo "========================================="
    echo "CI Verification Log"
    echo "========================================="
    echo "Start Time: $(date)"
    echo "Mode: ${branch:+branch ${branch}}${pr:+PR #${pr}}${sha:+ (sha ${sha})}"
  } >"${logfile}"

  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  # --sha: a full lowercase 40-hex SHA is taken as-is (it may name a commit that exists only
  # on the remote or a fork). Anything else (short SHA, tag, HEAD) must resolve to a local
  # commit; an unresolvable value is a usage error, never a "red" verdict.
  if [[ -n "${sha}" && ! "${sha}" =~ ^[0-9a-f]{40}$ ]]; then
    local resolved
    resolved=$(git rev-parse --verify --quiet "${sha}^{commit}" 2>/dev/null) ||
      _ci_usage "--sha ${sha} is not a local commit (pass the full 40-hex SHA, or fetch first)"
    _ci_note "Resolved --sha ${sha} -> ${resolved}"
    sha="${resolved}"
  fi

  # gh must never block on a prompt or decorate its output.
  export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 NO_COLOR=1

  # Comma-separated allow-list, normalised to one trimmed name per line.
  ci_required=""
  ci_ref_is_branch=0
  if [[ -n "${CGW_CI_REQUIRED_WORKFLOWS:-}" ]]; then
    ci_required=$(printf '%s' "${CGW_CI_REQUIRED_WORKFLOWS}" | tr ',' '\n' |
      sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | grep -v '^$')
  fi

  # [1] Applicability probe: anything missing here is "not CI's problem" (exit 3).
  log_section_start "PROBE" "${logfile}" >&2
  if [[ "${CGW_CI_VERIFY:-1}" != "1" ]]; then
    _ci_out "CI: not applicable (CGW_CI_VERIFY=${CGW_CI_VERIFY:-})"
    log_section_end "PROBE" "${logfile}" "0" >&2
    exit 3
  fi
  if ! cgw_require_gh 2>>"${logfile}"; then
    if command -v gh >/dev/null 2>&1; then
      _ci_out "CI: not applicable (gh CLI not authenticated; run gh auth login)"
    else
      _ci_out "CI: not applicable (gh CLI not installed)"
    fi
    log_section_end "PROBE" "${logfile}" "0" >&2
    exit 3
  fi
  ci_repo=""
  if ! ci_repo=$(cgw_remote_owner_repo "${CGW_REMOTE}"); then
    _ci_out "CI: not applicable (${CGW_REMOTE} is not a github.com remote)"
    log_section_end "PROBE" "${logfile}" "0" >&2
    exit 3
  fi
  _ci_note "Repo: ${ci_repo}"
  [[ -n "${ci_required}" ]] && _ci_note "Required workflows: $(echo "${ci_required}" | paste -sd ',' -)"
  log_section_end "PROBE" "${logfile}" "0" >&2

  local rc
  if [[ -n "${pr}" ]]; then
    _ci_pr_mode "${pr}" "${sha}"
    rc=$?
  else
    # Resolve the commit the push landed: --sha, else the remote tip of the branch (or the
    # commit a tag of that name points at).
    if [[ -z "${sha}" ]]; then
      sha=$(cgw_net_git ls-remote "${CGW_REMOTE}" "refs/heads/${branch}" 2>>"${logfile}" | awk 'NR==1 {print $1}')
      [[ -n "${sha}" ]] && ci_ref_is_branch=1
      if [[ -z "${sha}" ]]; then
        # ls-remote lists the tag object first and its peeled ^{} commit second (annotated
        # tags only); the run is on the commit, so prefer the peeled line.
        sha=$(cgw_net_git ls-remote "${CGW_REMOTE}" "refs/tags/${branch}^{}" "refs/tags/${branch}" 2>>"${logfile}" |
          awk '$2 ~ /\^\{\}$/ {p = $1} $2 !~ /\^\{\}$/ {t = $1} END {print (p != "" ? p : t)}')
      fi
      if [[ ! "${sha}" =~ ^[0-9a-f]{40}$ ]]; then
        _ci_out "CI: unverified -- could not resolve ${CGW_REMOTE}/${branch} to a commit (pushed?)"
        exit 2
      fi
    fi
    _ci_note "Judging ${branch} @ ${sha}"
    _ci_branch_mode "${branch}" "${sha}"
    rc=$?
  fi
  _ci_note "Full log: ${logfile}"
  exit "${rc}"
}

main "${@}"
