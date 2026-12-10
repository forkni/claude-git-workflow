#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# _lib_remote.sh - Remote and network helpers for claude-git-workflow scripts
# Usage: sourced automatically by _common.sh -- do not source directly
#
# Functions:
#   cgw_rev_count()             - Commits reachable from <tip> but not <base>
#   cgw_net_git()               - Network git call with CGW_NET_TIMEOUT (GNU timeout)
#   cgw_remote_reachable()      - Probe a remote with git ls-remote
#   cgw_remote_branch_exists()  - Check a branch on a remote
#   cgw_remote_owner_repo()     - Echo owner/repo for a remote URL
#   cgw_default_branch()        - Echo the repo's default branch
#   cgw_require_gh()            - Verify the gh CLI is installed and authenticated
#   cgw_pr_view()               - Echo one field of a PR via gh pr view --jq
#
# Uses err() and the CGW_* settings from _common.sh / _config.sh at call time.

# cgw_rev_count <base> <tip>
# Outputs the number of commits reachable from <tip> but not from <base>.
# Accepts any git ref (branch names, remote-tracking refs, SHAs).
# Exits non-zero on git failure; callers own their fallback (e.g. || echo "0").
cgw_rev_count() {
  git rev-list --count "${1}..${2}" 2>/dev/null
}

# _cgw_gnu_timeout_available
# Exits 0 when the `timeout` on PATH is a coreutils one, GNU or uutils (probed once per resolved
# path and cached). Windows ships C:\Windows\System32\timeout.exe -- a sleep
# command, not a wrapper -- that can shadow it, so a bare `command -v timeout`
# is not enough: those answer `--version` with "(GNU coreutils)" or "(uutils coreutils)" (the
# default on Ubuntu 26.04), the Windows
# one rejects the flag.
_CGW_TIMEOUT_PROBED_PATH=""
_CGW_TIMEOUT_IS_GNU=0
_cgw_gnu_timeout_available() {
  local tpath
  tpath="$(command -v timeout 2>/dev/null)" || return 1
  if [[ "${tpath}" != "${_CGW_TIMEOUT_PROBED_PATH}" ]]; then
    local banner
    banner="$(timeout --version 2>/dev/null | head -n 1)" || banner=""
    _CGW_TIMEOUT_PROBED_PATH="${tpath}"
    if [[ "${banner}" == *"GNU coreutils"* || "${banner}" == *"uutils coreutils"* ]]; then _CGW_TIMEOUT_IS_GNU=1; else _CGW_TIMEOUT_IS_GNU=0; fi
  fi
  [[ "${_CGW_TIMEOUT_IS_GNU}" == "1" ]]
}

# cgw_net_git <git args...>
# Drop-in for `git` on commands that talk to a remote (fetch, push, pull,
# ls-remote, remote prune): runs git under `timeout ${CGW_NET_TIMEOUT}s` so an
# unreachable or hung remote cannot block a script forever. stdin, stdout,
# stderr and git's exit code pass through unchanged, except that a timeout
# returns 124 (GNU timeout's code) after printing an [ERROR] naming the
# operation, the limit and the knob.
#   CGW_NET_TIMEOUT=0           plain git, no limit
#   no GNU `timeout` on PATH    plain git (see _cgw_gnu_timeout_available)
#   CGW_NON_INTERACTIVE=1       also sets GIT_TERMINAL_PROMPT=0 (unless already set),
#                               so a credential prompt fails fast instead of waiting
#                               for input that never comes. Interactive runs keep
#                               their prompts, and `timeout --foreground` keeps git
#                               attached to the terminal so those prompts still work.
cgw_net_git() {
  local limit
  limit=$(_cgw_net_limit)
  local -a wrap=()
  if ((limit > 0)) && _cgw_gnu_timeout_available; then
    wrap=(timeout)
    [[ "${CGW_NON_INTERACTIVE:-0}" == "1" ]] || wrap+=(--foreground)
    wrap+=("${limit}s")
  fi

  local rc
  if [[ "${CGW_NON_INTERACTIVE:-0}" == "1" ]]; then
    GIT_TERMINAL_PROMPT="${GIT_TERMINAL_PROMPT:-0}" ${wrap[@]+"${wrap[@]}"} git "$@"
  else
    ${wrap[@]+"${wrap[@]}"} git "$@"
  fi
  rc=$?
  if ((rc == 124)) && ((${#wrap[@]} > 0)); then
    local op="${1:-command}"
    [[ "${op}" == "remote" && -n "${2:-}" ]] && op="remote ${2}"
    _cgw_net_timeout_err "${op}" "${limit}"
    return 124
  fi
  return "${rc}"
}

# _cgw_net_limit -- the limit cgw_net_git applies: CGW_NET_TIMEOUT when it is a
# whole number of seconds, else the default 600. One place, so the timeout
# messages always name the limit that was used.
_cgw_net_limit() {
  local limit="${CGW_NET_TIMEOUT:-600}"
  [[ "${limit}" =~ ^[0-9]+$ ]] || limit=600
  printf '%s\n' "${limit}"
}

# _cgw_net_timeout_err <git subcommand> <seconds>
_cgw_net_timeout_err() {
  err "git ${1} timed out after ${2}s (remote unreachable or hung). Raise the limit, or set 0 to disable it: CGW_NET_TIMEOUT=<seconds>"
}

# cgw_remote_reachable <remote>
# Exits 0 when <remote> is reachable, non-zero otherwise (124 = timed out). Silent
# apart from the one-line timeout error.
# Uses git ls-remote with no ref pattern — exits non-zero on any connection failure.
cgw_remote_reachable() {
  local rc=0
  # Output is discarded here, so cgw_net_git's timeout error is re-issued below.
  cgw_net_git ls-remote "${1}" >/dev/null 2>&1 || rc=$?
  if ((rc == 124)); then _cgw_net_timeout_err ls-remote "$(_cgw_net_limit)"; fi
  return "${rc}"
}

# cgw_remote_branch_exists <remote> <branch>
# Exits 0 when <branch> exists on <remote>, non-zero otherwise. Silent apart from
# the one-line timeout error (exit 124).
# Accepts a plain branch name; builds refs/heads/ internally.
#
# Contract: the exit code is git ls-remote's raw exit code, unmodified --
# 0 = exists, 2 = genuinely absent, anything else (128 = unreachable/auth
# failure, 124 = timed out, etc.) = the probe itself failed and must NOT be
# read as absent.
# `if cgw_remote_branch_exists ...` callers that only branch on zero/non-zero
# are fine either way; a caller that needs to tell "absent" apart from "probe
# failed" (e.g. before weakening a force-push guard) must capture "$?" itself
# rather than treating this as a plain boolean.
cgw_remote_branch_exists() {
  local rc=0
  cgw_net_git ls-remote --exit-code "${1}" "refs/heads/${2}" >/dev/null 2>&1 || rc=$?
  if ((rc == 124)); then _cgw_net_timeout_err ls-remote "$(_cgw_net_limit)"; fi
  return "${rc}"
}

# cgw_remote_owner_repo <remote>
# Echoes "<owner>/<repo>" parsed from <remote>'s configured URL, for github.com
# SSH/HTTPS remotes only. Returns 1 and prints nothing if <remote> is unset or
# its URL isn't a recognizable github.com URL.
#
# Reads remote.<remote>.pushurl first, falling back to remote.<remote>.url
# when pushurl is unset -- a remote with a separate fetch/push URL (e.g.
# fetch=upstream, push=fork) is actually targeted, on push, at pushurl, so
# that is the identity that must drive gh's --repo. Reads the RAW config
# value (`git config --get`), not `git remote get-url` -- the latter expands
# any `url.<base>.insteadOf` rewrite and would report the rewritten transport
# (e.g. a corporate mirror or, in tests, a local bare repo) instead of the
# remote's real GitHub identity. Used by create_pr.sh to pass gh CLI an
# explicit `--repo`: without it, `gh pr create` resolves the target repo
# itself and -- when the remote is a fork -- defaults to the fork's
# parent/upstream repo, silently opening (or failing to open) the PR against
# the wrong repository.
#
# Accepts github.com, www.github.com, and ssh.github.com (SSH-over-443) as
# hosts, matched case-insensitively. Parses by decomposing the URL into
# (scheme, host, path) rather than matching whole-URL shapes with per-form
# regexes -- the latter is what silently mis-parsed a port as the owner
# (ssh://...:22/owner/repo) and left a trailing ".git" in place
# (.../repo.git/, where the "/" strip ran before the ".git" strip). Any
# unparseable or non-github.com URL returns 1 with nothing echoed; callers
# that need an explicit --repo (create_pr.sh) treat that as fatal.
cgw_remote_owner_repo() {
  local remote="$1"
  local url
  url=$(git config --get "remote.${remote}.pushurl" 2>/dev/null) || url=""
  # A pushurl with no ':' is a push-disabling placeholder (`git remote set-url
  # --push upstream no_push`, common on a fork's upstream remote), not a URL:
  # the remote's identity is then its fetch url.
  [[ "${url}" != *:* ]] && url=""
  if [[ -z "${url}" ]]; then
    url=$(git config --get "remote.${remote}.url" 2>/dev/null) || return 1
  fi
  [[ -z "${url}" ]] && return 1

  local scheme host path owner repo
  if [[ "${url}" =~ ^([A-Za-z][A-Za-z0-9+.-]*)://([^/@]+@)?([^/:]+)(:[0-9]+)?/(.+)$ ]]; then
    # scheme://[userinfo@]host[:port]/path -- userinfo captured only to
    # discard it (may carry a CI token; never echoed, never logged).
    scheme=$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')
    case "${scheme}" in ssh | https | http | git) ;; *) return 1 ;; esac
    host="${BASH_REMATCH[3]}"
    path="${BASH_REMATCH[5]}"
  elif [[ "${url}" =~ ^([^/@]+@)?([^/:]+):(.+)$ ]]; then
    # scp-like [user@]host:path -- ':' is the path separator here, so no port
    # can appear in this form. Conflating scp-like ':' with a URL port
    # separator is what made ssh://...:22/owner/repo parse "22" as the owner.
    # A Windows path (C:/...) also lands here and is rejected by the host
    # check below.
    host="${BASH_REMATCH[2]}"
    path="${BASH_REMATCH[3]}"
  else
    return 1
  fi

  host=$(printf '%s' "${host}" | tr '[:upper:]' '[:lower:]')
  case "${host}" in
    github.com | www.github.com | ssh.github.com) ;;
    *) return 1 ;;
  esac

  path="${path#/}"
  while [[ "${path}" == */ ]]; do path="${path%/}"; done
  # Strip ".git" AFTER trailing slashes, not before -- "repo.git/" does not
  # end in literal ".git", so the opposite order leaves ".git" in the result.
  path="${path%.git}"
  while [[ "${path}" == */ ]]; do path="${path%/}"; done

  owner="${path%%/*}"
  repo="${path#*/}"
  [[ "${owner}" == "${path}" ]] && return 1 # no '/' at all
  [[ -z "${owner}" ]] || [[ -z "${repo}" ]] && return 1
  [[ "${repo}" == */* ]] && return 1 # 3+ path segments is not a repo URL
  # This value is handed straight to `gh --repo`: constrain to GitHub's real
  # owner/repo charset and reject a leading '-' so it can never be read as a
  # flag by a downstream command line.
  [[ "${owner}" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
  [[ "${repo}" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
  [[ "${owner}" == -* ]] || [[ "${repo}" == -* ]] && return 1
  echo "${owner}/${repo}"
}

# cgw_default_branch [--refresh]
# Echoes the repository's default branch name (no remote prefix).
# Resolution order:
#   1. ${CGW_REMOTE}/HEAD symbolic ref (set by `git clone`, or `git remote set-head`)
#   2. CGW_TARGET_BRANCH (config default, e.g. "main") -- used when origin/HEAD is
#      unset, which is common for repos created via `remote add` + `push` rather
#      than `git clone` (origin/HEAD is only auto-populated by a clone).
# Pass --refresh to attempt `git remote set-head ${CGW_REMOTE} --auto` first
# (requires network access to CGW_REMOTE; failure is silently ignored so this
# stays usable offline). Returns 0 always.
cgw_default_branch() {
  if [[ "${1:-}" == "--refresh" ]]; then
    git remote set-head "${CGW_REMOTE}" --auto >/dev/null 2>&1 || true
  fi
  local ref
  ref="$(git symbolic-ref --quiet --short "refs/remotes/${CGW_REMOTE}/HEAD" 2>/dev/null)"
  if [[ -n "${ref}" ]]; then
    echo "${ref#"${CGW_REMOTE}"/}"
  else
    echo "${CGW_TARGET_BRANCH}"
  fi
}

# cgw_require_gh
# Verifies the gh CLI is installed and authenticated.
# Prints an [ERROR] line via err() and returns 1 on either failure.
# Silent, returns 0, on success. Callers own any section logging around it
# (see create_pr.sh, pr_checkout.sh).
cgw_require_gh() {
  if ! command -v gh >/dev/null 2>&1; then
    err "gh CLI not found. Install from https://cli.github.com/"
    return 1
  fi
  if ! gh auth status >/dev/null 2>&1; then
    err "gh CLI not authenticated. Run: gh auth login"
    return 1
  fi
  return 0
}

# cgw_pr_view <owner/repo> <number> <json-field> <jq-expr>
# Echoes one field of a PR via gh's built-in --jq (no external jq needed), with
# CRs stripped (gh on Windows can emit CRLF). gh's exit status reaches the caller
# through pipefail; callers fall back on an empty value.
cgw_pr_view() {
  gh pr view "${2}" --repo "${1}" --json "${3}" --jq "${4}" 2>/dev/null | tr -d '\r'
}

# cgw_active_workflows <owner/repo> [logfile]
# Echoes the names of the repo's active GitHub Actions workflows, one per line, with
# CRs stripped. Empty output with status 0 means "no CI in this repo"; a non-zero
# status (gh failed) means "unknown" -- gh's exit status reaches the caller through
# pipefail, so a fail-closed caller must test it. gh's stderr goes to [logfile]
# (default: discarded).
cgw_active_workflows() {
  gh workflow list --repo "${1}" --json name,state --jq '.[] | select(.state == "active") | .name' 2>>"${2:-/dev/null}" | tr -d '\r'
}

# cgw_workflow_may_run_on_pr <owner/repo> <workflow-name> [logfile]
# Returns 0 when the workflow can report checks on a pull request: its YAML (default
# branch) mentions pull_request, which also matches pull_request_target, outside comment
# lines. Returns 1 only when the YAML was read and has no such trigger (tag-only,
# schedule, push-only or workflow_dispatch workflows). An unreadable YAML returns 0:
# unknown counts as "may run", so a gate built on this fails closed.
cgw_workflow_may_run_on_pr() {
  local yaml
  # The name is repo-controlled (the workflow's `name:`), so flags go first and `--` ends
  # option parsing: a name such as "--web" stays a positional argument.
  yaml=$(gh workflow view --repo "${1}" --yaml -- "${2}" 2>>"${3:-/dev/null}" | tr -d '\r') || return 0
  [[ -n "${yaml}" ]] || return 0
  grep -v '^[[:space:]]*#' <<<"${yaml}" | grep -q 'pull_request'
}

# cgw_workflow_may_run_on_push <owner/repo> <workflow> <branch> [logfile]
# <workflow> is a name or a file name (`ci.yml`). Returns 0 when a push to the branch <branch>
# can start the workflow. Returns 1 only when the YAML (as it is on <branch>) was read, its
# triggers are a block under a top-level `on:` key, and that block shows that it cannot:
#   - neither `push` nor `create` is a word in the block, or
#   - the `push:` key has a `branches:` list and no pattern matches <branch>, or
#   - the `push:` key has a tag filter and no branch filter (GitHub then ignores branch pushes).
# Any other form returns 0: an unreadable YAML, `on: push`, `on: [push, ...]`, `push: {...}`,
# a `create` trigger, a `branches-ignore:` filter, a quoted or merged (`<<`) filter key, a filter key with a space before its colon, a tab,
# a pattern with a character other than letters, digits, `.`, `_`, `/`, `-` and `*` (GitHub
# reads `?`, `+`, `[` and `!` in its own way), an unquoted leading `*` (a YAML alias), a list
# form the reader does not know. Unknown counts as "may run", so a caller that skips a wait on
# the answer 1 fails toward waiting. A `*` is matched as bash does (it also matches `/`), and
# `**/` is read as `*` (GitHub lets it match no folder), which can only add matches. Do not
# call it for a tag.
cgw_workflow_may_run_on_push() {
  local yaml on_block block branch="${3}" pattern patterns star='*'
  yaml=$(gh workflow view --repo "${1}" --yaml --ref "${branch}" -- "${2}" 2>>"${4:-/dev/null}" | tr -d '\r') || return 0
  [[ -n "${yaml}" ]] || return 0
  yaml=$(grep -v '^[[:space:]]*#' <<<"${yaml}")
  [[ "${yaml}" != *$'\t'* ]] || return 0
  # The lines under the top-level block-form `on:` key (also written "on": or 'on':).
  on_block=$(awk '
    found && /^[[:space:]]*$/ { next }
    found && /^[^ ]/ { exit }
    found { print; next }
    /^(on|"on"|\047on\047):[[:space:]]*$/ { found = 1 }
  ' <<<"${yaml}")
  [[ -n "${on_block}" ]] || return 0
  grep -Eqw 'push|create' <<<"${on_block}" || return 1
  grep -qw 'create' <<<"${on_block}" && return 0
  # The lines under the `push:` key that is a direct child of `on:`.
  block=$(awk '
    function indent(s) { match(s, /^ */); return RLENGTH }
    NR == 1 { child = indent($0) }
    found && indent($0) <= child { exit }
    found { print; next }
    indent($0) == child && /^ *push:[[:space:]]*$/ { found = 1 }
  ' <<<"${on_block}")
  [[ -n "${block}" ]] || return 0
  # A quoted key (grep has no `\047`: the `'` is literal), or a key with a space before its colon.
  grep -Eq "<<|^ *[\"']|branches-ignore|^ *[A-Za-z_-]+[[:space:]]+:" <<<"${block}" && return 0
  if ! grep -q '^ *branches:' <<<"${block}"; then
    grep -Eq '^ *tags(-ignore)?:' <<<"${block}" && return 1
    return 0
  fi
  # Patterns of `branches:`, one per line: the inline list `[a, b]` or the `- a` items below
  # it. A form the reader does not know gives `?`.
  patterns=$(awk '
    function indent(s) { match(s, /^ */); return RLENGTH }
    function clean(s) {
      sub(/[[:space:]]+#.*$/, "", s)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
      if (s ~ /^".*"$/ || s ~ /^\047.*\047$/) s = substr(s, 2, length(s) - 2)
      else if (s ~ /^\*/) s = "?" # an unquoted leading * is a YAML alias, not a pattern
      return s
    }
    inlist && indent($0) <= depth && $0 !~ /^ *- / { exit }
    inlist && /^ *- / { sub(/^ *- /, ""); print clean($0); next }
    inlist { print "?"; exit }
    /^ *branches:/ {
      depth = indent($0)
      rest = $0
      sub(/^ *branches:[[:space:]]*/, "", rest)
      if (rest ~ /^\[.*\]$/) {
        gsub(/^\[|\]$/, "", rest)
        n = split(rest, items, ",")
        for (i = 1; i <= n; i++) print clean(items[i])
        exit
      }
      if (rest != "") { print "?"; exit }
      inlist = 1
    }
  ' <<<"${block}")
  [[ -n "${patterns}" ]] || return 0
  while IFS= read -r pattern; do
    [[ "${pattern}" =~ ^[A-Za-z0-9._/*-]+$ ]] || return 0
    # GitHub lets `**/` match no folder at all; `*` in its place only adds matches.
    pattern="${pattern//\*\*\//${star}}"
    # shellcheck disable=SC2053  # the right side is a glob pattern on purpose
    [[ "${branch}" == ${pattern} ]] && return 0
  done <<<"${patterns}"
  return 1
}
