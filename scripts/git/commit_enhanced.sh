#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alexander Korneev
# SPDX-License-Identifier: MIT
# commit_enhanced.sh - Enhanced commit workflow with validation and logging
# Purpose: Safe commit with lint check, local-file protection, and conventional format
# Usage: ./scripts/git/commit_enhanced.sh [OPTIONS] "commit message"
#
# Globals:
#   SCRIPT_DIR       - Directory containing this script
#   PROJECT_ROOT     - Auto-detected git repo root (set by _config.sh)
#   logfile          - Set by init_logging
#   CGW_LOCAL_FILES  - Space-separated list of files never to commit
#   CGW_ALL_PREFIXES - Allowed commit message type prefixes
# Arguments:
#   --non-interactive  Skip all prompts
#   --interactive      Force interactive mode even without TTY
#   --only <pathspec>  Stage only listed paths (repeatable); resets index first
#   --staged-only      Use pre-staged files only, skip auto-staging
#   --all              Force bulk-stage all tracked changes (override pre-stage respect)
#   --no-venv          Use system ruff instead of .venv ruff
#   --skip-lint        Skip all lint checks
#   --skip-md-lint     Skip markdown lint only (CGW_MARKDOWNLINT_CMD step)
#   --strict-untracked Refuse to commit while untracked (non-ignored) files are left out
#   --no-untracked-check  Do not warn about untracked files left out of the commit
#   --body <text>      Add a body paragraph after the subject (repeatable, kept in order)
#   --body-file <path> Add the file's text as body (`-` reads stdin); repeatable with --body
#   -h, --help         Show help
#
# Staging behavior (non-interactive):
#   - If anything is pre-staged AND unstaged changes exist: commits pre-staged only
#     (warns about unstaged files that are being left out). Use --all to override.
#   - If nothing is pre-staged: auto-stages all tracked changes (legacy behavior).
#   - --only <path>: explicit selection, resets index, stages listed paths only.
#     Force-stages (git add -f) paths already tracked, so a path that became
#     gitignored after it was first committed can still be selected explicitly.
#   - An "amend! <subject>" commit with nothing to commit is made empty
#     (git --allow-empty): a message-only change that --autosquash folds into
#     its target. Every other subject still needs a change to commit.
# Returns:
#   0 on successful commit, 1 on failure

set -uo pipefail
# Note: set -e intentionally omitted -- git diff/diff-index use exit codes for signaling

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/_common.sh"

# A half-applied update can pair this script with older libraries. A missing function exits
# 127, and a check that calls it reads that as a plain "no". Refuse instead.
_NEEDS=(cgw_amend_message_ok cgw_check_commit_message cgw_commit_message_mode cgw_commit_subject
  cgw_commit_subject_length cgw_confirm cgw_filter_local_files cgw_is_local_file cgw_is_log_path
  cgw_paths_diverging_from_index cgw_run_format_check cgw_run_lint_check cgw_run_lint_fix
  cgw_run_markdownlint_check cgw_run_markdownlint_fix cgw_run_staged_checks
  cgw_run_with_lock_retry cgw_set_non_interactive cgw_set_reflog_action cgw_staged_files_for_lint
  cgw_staged_files_for_md cgw_staged_paths_diverging_from_index cgw_validated_path_set)
for _fn in "${_NEEDS[@]}"; do
  declare -F "${_fn}" >/dev/null && continue
  echo "[ERROR] ${SCRIPT_DIR} libraries do not match commit_enhanced.sh: no ${_fn}. Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>" >&2
  exit 1
done
cgw_set_reflog_action "commit_enhanced"

generate_analysis_report() {
  cat >"${reportfile}" <<EOF
# Enhanced Commit Workflow Analysis Report

**Date**: $(date)
**Branch**: ${current_branch}
**Status**: SUCCESS

## Files Committed

$(git diff HEAD~1 --name-status 2>/dev/null)

## Commit Details

$(git log -1 --pretty=format:"- **Hash**: %H%n- **Message**: %s%n- **Author**: %an%n- **Date**: %ad%n" 2>/dev/null)

## Validations Passed

- [OK] No local-only files committed
- [OK] Branch-specific validations passed
- [OK] Code quality checks passed (or auto-fixed)
- [OK] Conventional commit format validated

## Logs

- Execution log: \`${logfile}\`
- Analysis report: \`${reportfile}\`

EOF

  echo "End Time: $(date)" >>"${logfile}"
}

unstage_local_only_files() {
  local f
  # Only target add/modify entries — staged deletions of local-only files are the
  # documented `git rm --cached` untrack workflow and must not be unstaged.
  # Matches the --diff-filter=AM contract in hooks/pre-commit.
  while read -r f; do
    git reset HEAD "${f}" 2>/dev/null || true
  done < <(git diff --cached --name-only --diff-filter=AM | cgw_filter_local_files)
}

# Re-stage files after lint/markdown auto-fix, then remove any local-only
# files the fixer may have touched. Takes explicit params because main()
# locals are not visible to script-level functions in bash.
#
# Re-stages every originally-staged path EXCEPT ones already flagged
# partially staged (index differs from working tree at snapshot time --
# the moral equivalent of `git add -p` picking one hunk). Whole-file
# re-staging one of those would silently promote unstaged content into the
# index, defeating the user's selection. This applies uniformly in bulk and
# staged-only mode: bulk mode's originally_staged_files already reflects the
# post `git add -u` index (see the snapshot site in main()), so replaying it
# here -- rather than issuing a second `git add -u` -- also avoids sweeping
# in any file a concurrent process modified in the gap since that snapshot.
_restage_after_fix() {
  local originally_staged_files="$1"
  local partially_staged_files="$2"

  local -A _partial=()
  local _pf
  while IFS= read -r _pf; do
    [[ -n "${_pf}" ]] && _partial["${_pf}"]=1
  done <<<"${partially_staged_files}"

  local f
  local -a _skipped=()
  while IFS= read -r f; do
    [[ -z "${f}" ]] && continue
    if [[ -n "${_partial[${f}]:-}" ]]; then
      _skipped+=("${f}")
      continue
    fi
    # -f: these paths came from a prior `git diff --cached` snapshot, so
    # they're already tracked/staged -- force-add survives a .gitignore
    # added between staging and this re-stage (see --only loop above).
    git add -f -- "${f}" 2>/dev/null || true
  done <<<"${originally_staged_files}"

  if [[ ${#_skipped[@]} -gt 0 ]]; then
    echo "[!] Auto-fix touched a partially-staged file; leaving it as-is to preserve your staged hunks: ${_skipped[*]}"
  fi

  unstage_local_only_files
}

# Pure staging-mode decision for a run. Prints 1 (commit the index as-is),
# 0 (bulk-stage tracked changes first), or "auto" -- staged-only, detected
# rather than requested: the user pre-staged a selection AND has unstaged
# changes, so respect the selection (the caller explains why). --staged-only
# (or --only) wins over --all; --all wins over auto-detection.
#   _effective_staged_only <staged_only> <all_flag> <has_staged> <has_unstaged>
_effective_staged_only() {
  if [[ $1 -eq 1 ]]; then
    echo 1
  elif [[ $2 -eq 1 ]]; then
    echo 0
  elif [[ $3 -ne 0 ]] && [[ $4 -ne 0 ]]; then
    echo auto
  else
    echo 0
  fi
}

# [3.5] Congruence guard: the lint/format/markdown checks validate the WORKING
# TREE, but `git commit` records the INDEX. If a staged file CGW actually
# validated (a lint-eligible file when a code checker is configured, or a *.md
# file when markdownlint genuinely ran) has a blob that differs from what's on
# disk, CGW would commit content it never validated -- silently. Covers both
# the gate-skip case (working tree already clean, stale staged blob) and a
# re-stage that silently failed to update the index. Runs once, after both the
# lint/format and markdown auto-fix blocks, so one check covers both paths --
# see cgw_validated_path_set and docs/adr/0001-partial-staging-fails-closed.md.
#
#   _congruence_guard <md_skipped> <whole_file_intent>
#
# <md_skipped> is main()'s skip_md_lint, forwarded explicitly rather than
# exported into CGW_SKIP_MD_LINT (see cgw_validated_path_set's header). It
# feeds both detection and the re-verify below, so the two always see the same
# validated path set.
#
# <whole_file_intent> 1 = staging intent is whole-file (bulk/--all, or --only
# <paths>): re-staging a diverging file is safe, so re-stage and re-verify.
# 0 = genuine partial staging (--staged-only, or auto-detected pre-stage +
# unstaged, with no --only) may intentionally leave index != working tree --
# never silently re-stage there; fail closed unless
# CGW_ALLOW_STAGED_DIVERGENCE=1. Returns 1, after reporting, to abort.
_congruence_guard() {
  local md_skipped="$1" whole_file_intent="$2"
  local -a diverged=()
  local f
  while IFS= read -r f; do
    [[ -n "${f}" ]] && diverged+=("${f}")
  done < <(cgw_validated_path_set "${md_skipped}" | cgw_paths_diverging_from_index)

  [[ ${#diverged[@]} -eq 0 ]] && return 0

  if [[ ${whole_file_intent} -eq 1 ]]; then
    echo "[!] Validated working tree diverges from staged blob; re-staging: ${diverged[*]}"
    for f in "${diverged[@]}"; do
      git add -f -- "${f}"
    done
    unstage_local_only_files
    # Re-verify: a path that still can't be re-staged (e.g. assume-unchanged/
    # skip-worktree) stays divergent -- fail closed rather than commit
    # unvalidated content.
    if cgw_validated_path_set "${md_skipped}" | cgw_paths_diverging_from_index >/dev/null; then
      err "Staged content still diverges from the validated working tree; aborting."
      return 1
    fi
  elif [[ "${CGW_ALLOW_STAGED_DIVERGENCE:-0}" == "1" ]]; then
    echo "[!] staged-only: committing staged blob that differs from the validated working tree (CGW_ALLOW_STAGED_DIVERGENCE=1)"
  else
    err "Staged content differs from the validated working tree for: ${diverged[*]}"
    err "CGW validated the working tree but would commit a different staged blob."
    err "  - To commit exactly your staged hunks:  CGW_ALLOW_STAGED_DIVERGENCE=1"
    err "  - To bypass the checks entirely:        --skip-lint"
    err "  - To commit the full working-tree file: git add ${diverged[*]}  (DISCARDS your hunk selection)"
    return 1
  fi
}

# Auto-fix one check family, re-stage the result, then re-run the same check
# over the same files -- the sequence every auto-fix branch (interactive or
# not, code or markdown) must follow. Takes the staged-file snapshots
# explicitly for the same reason _restage_after_fix does. Returns 1, after
# reporting, when errors remain; the caller aborts the commit.
#   _fix_restage_recheck <lint|md> <originally_staged_files> <partially_staged_files> <file>...
_fix_restage_recheck() {
  local kind="$1" originally_staged_files="$2" partially_staged_files="$3"
  shift 3
  local remaining=0
  case "${kind}" in
    lint)
      cgw_run_lint_fix "$@"
      _restage_after_fix "${originally_staged_files}" "${partially_staged_files}"
      # Re-check after fix (same staged scope)
      cgw_run_lint_check "$@" || remaining=1
      cgw_run_format_check "$@" || remaining=1
      if [[ ${remaining} -eq 1 ]]; then
        err "Code quality errors remain after auto-fix"
        return 1
      fi
      ;;
    md)
      cgw_run_markdownlint_fix "$@"
      _restage_after_fix "${originally_staged_files}" "${partially_staged_files}"
      # Re-check after fix (same staged scope)
      cgw_run_markdownlint_check "$@" || remaining=1
      if [[ ${remaining} -eq 1 ]]; then
        err "Markdown lint errors remain after auto-fix"
        return 1
      fi
      ;;
  esac
}

# Untracked-file notice. `git add -u` never stages new files, so a new module
# is silently left out unless named with --only (Kofler, "Scripting" p.361: his
# git-acp lists them and only warns, since blocking is annoying). Lists
# `git ls-files --others --exclude-standard` entries -- by definition not in
# the index, so not part of this commit -- minus local-only files (same
# matcher as every other enforcement point). Warning only (stderr, with the
# count and the first _UNTRACKED_LIST_MAX paths); with <strict>=1 it instead
# refuses and returns 1 so the caller aborts before anything is committed.
#   _untracked_notice <strict 0|1>
_UNTRACKED_LIST_MAX=10
_untracked_notice() {
  local strict="$1" f
  local -a left_out=()
  while IFS= read -r -d '' f; do
    cgw_is_local_file "${f}" && continue
    # The log folder (logs/ or CGW_LOG_DIR) holds this very run's log: CGW's own
    # output is never "a file you forgot", even if CGW_LOCAL_FILES was overridden.
    cgw_is_log_path "${f}" && continue
    left_out+=("${f}")
  done < <(git ls-files -z --others --exclude-standard 2>/dev/null)

  local total=${#left_out[@]}
  [[ ${total} -eq 0 ]] && return 0

  local i shown=${_UNTRACKED_LIST_MAX}
  [[ ${total} -lt ${shown} ]] && shown=${total}
  if [[ "${strict}" -eq 1 ]]; then
    err_tee "[X] --strict-untracked: ${total} untracked file(s) are not part of this commit; nothing was committed:"
  else
    err_tee "[WARN] ${total} untracked file(s) are NOT included in this commit:"
  fi
  for ((i = 0; i < shown; i++)); do
    err_tee "  ?? ${left_out[i]}"
  done
  ((total > shown)) && err_tee "  ... and $((total - shown)) more"
  if [[ "${strict}" -eq 1 ]]; then
    err_tee "Resolve each one, then re-run:"
    err_tee "  - include it:           git add <path>  (or --only <path>)"
    err_tee "  - never track it:       add it to .gitignore"
    err_tee "  - keep it local-only:   add it to CGW_LOCAL_FILES in .cgw.conf"
    err_tee "  - ignore this check:    --no-untracked-check (or CGW_UNTRACKED_CHECK=0)"
    return 1
  fi
  err_tee "(warning only -- git add <path>, .gitignore, or CGW_LOCAL_FILES to resolve; --no-untracked-check silences)"
  return 0
}

# Print the text of a --body-file argument (`-` = stdin) with its trailing newlines
# dropped. Returns 1, after an [ERROR] on stderr, when the file cannot be read or
# holds only whitespace: a body the caller asked for must not vanish silently.
#   _read_body_file <path|->
_read_body_file() {
  local path="$1" text
  if [[ "${path}" == "-" ]]; then
    text="$(cat)" || {
      echo "[ERROR] --body-file -: could not read stdin" >&2
      return 1
    }
  else
    if [[ ! -f "${path}" ]] || [[ ! -r "${path}" ]]; then
      echo "[ERROR] --body-file: cannot read '${path}'" >&2
      return 1
    fi
    text="$(<"${path}")"
  fi
  # A CRLF file (a Windows editor) would hand CGW_FREEFORM_MESSAGE_CHECK lines
  # that end in CR. git strips them from the commit, so drop them here too.
  text="${text//$'\r'/}"
  if [[ -z "${text//[[:space:]]/}" ]]; then
    echo "[ERROR] --body-file ${path}: the body is empty" >&2
    return 1
  fi
  printf '%s' "${text}"
}

# Join the body paragraphs with one blank line between them and print the result.
#   _join_body <paragraph>...
_join_body() {
  local joined="" part
  for part in "$@"; do
    if [[ -n "${joined}" ]]; then
      joined+=$'\n\n'
    fi
    joined+="${part}"
  done
  printf '%s' "${joined}"
}

# Print the usage text for --help.
_usage() {
  echo "Usage: ./scripts/git/commit_enhanced.sh [OPTIONS] \"commit message\""
  echo ""
  echo "Enhanced commit workflow with lint validation and local-only file protection."
  echo ""
  echo "Options:"
  echo "  --non-interactive   Skip all prompts (auto-fix lint; staging as below)"
  echo "  --interactive       Force interactive mode even without TTY"
  echo "  --only <pathspec>   Stage only listed paths (repeatable); resets index first"
  echo "  --staged-only       Use pre-staged files only, skip auto-staging"
  echo "  --all               Force bulk-stage all tracked changes (overrides pre-stage respect)"
  echo "  --no-venv           Use system ruff instead of .venv ruff"
  echo "  --skip-lint         Skip all lint checks (code + markdown)"
  echo "  --skip-md-lint      Skip markdown lint only (CGW_MARKDOWNLINT_CMD step)"
  echo "  --strict-untracked  Refuse to commit while untracked (non-ignored, non-local-only)"
  echo "                      files are left out of the commit (default: warn only)"
  echo "  --no-untracked-check  Do not warn about untracked files left out of the commit"
  echo "  --sign              GPG/SSH-sign the commit (git commit -S)"
  echo "  --no-sign           Disable signing even if CGW_SIGN_COMMITS=1"
  echo "  --body <text>       Add <text> as a body paragraph after the subject (repeatable;"
  echo "                      paragraphs are kept in order, separated by a blank line)"
  echo "  --body-file <path>  Add the text of <path> as body (\`-\` reads stdin); repeatable,"
  echo "                      and mixes with --body in the order given"
  echo "  -h, --help          Show this help"
  echo ""
  echo "Staging defaults (non-interactive):"
  echo "  1. Pre-staged + unstaged present -> commits pre-staged only (warns)"
  echo "  2. Nothing pre-staged            -> auto-stages all tracked changes"
  echo "  3. --only <path>                 -> resets index, stages only listed paths"
  echo "  4. --all                         -> always bulk-stage (old default)"
  echo "  With CGW_REQUIRE_EXPLICIT_STAGING=1, case 2 refuses: use --only, --staged-only or --all"
  echo ""
  echo "Commit message format: <type>: <message>"
  echo "  Standard types: feat fix docs chore test refactor style perf build ci revert"
  echo "  Configure extras via CGW_EXTRA_PREFIXES in .cgw.conf"
  echo ""
  echo "Commit message body:"
  echo "  The positional message is the subject (it may hold a body after a newline too)."
  echo "  The format check and the length caps read the subject line only. --body and"
  echo "  --body-file add the body after one blank line; line breaks stay as given, so a"
  echo "  last paragraph of trailer lines stays a git trailer block:"
  echo "    ./scripts/git/commit_enhanced.sh --only src/a.py \"fix: guard nil response\" \\"
  echo "      --body \"Timeouts return nil; treat them as a failed request.\" \\"
  echo "      --body \"Co-Authored-By: Name <name@example.com>\""
  echo ""
  echo "Message-only change (autosquash):"
  echo "  An \"amend! <target subject>\" commit with nothing to commit is made empty, so"
  echo "  rebase_safe.sh --autosquash replaces only the target's message with the body."
  echo "  In a dirty tree, add --staged-only and stage nothing:"
  echo "    ./scripts/git/commit_enhanced.sh --staged-only \\"
  echo "      \"amend! feat: add the parser\" --body \"feat: add the config parser\""
  echo "  Every other subject with nothing to commit stops with \"No changes to commit\"."
  echo ""
  echo "During a merge (MERGE_HEAD present), the message is optional:"
  echo "  with none, uses git's prepared merge message (comments stripped)."
  echo "  Merge-conclusion commits skip the conventional-format check and"
  echo "  the subject-length hard cap (pre-push exempts merge commits too)."
  echo ""
  echo "Environment:"
  echo "  CGW_NON_INTERACTIVE=1   Same as --non-interactive"
  echo "  CGW_NON_INTERACTIVE=0   Read answers from stdin (piped answers are ignored otherwise)"
  echo "  CGW_STAGED_ONLY=1       Same as --staged-only"
  echo "  CGW_ALL=1               Same as --all"
  echo "  CGW_NO_VENV=1           Same as --no-venv"
  echo "  CGW_SKIP_LINT=1         Same as --skip-lint"
  echo "  CGW_SKIP_MD_LINT=1      Same as --skip-md-lint"
  echo "  CGW_SIGN_COMMITS=1      Same as --sign (sign all commits by default)"
  echo "  CGW_STRICT_UNTRACKED=1  Same as --strict-untracked"
  echo "  CGW_UNTRACKED_CHECK=0   Same as --no-untracked-check (wins over strict)"
  echo "  (Also: CLAUDE_GIT_NON_INTERACTIVE, CLAUDE_GIT_STAGED_ONLY, CLAUDE_GIT_NO_VENV)"
  echo ""
  echo "Protected files (never committed): configured via CGW_LOCAL_FILES in .cgw.conf"
  echo "  Default: CLAUDE.md MEMORY.md .claude/ logs/"
}

# [1] --only: reset the index and stage exactly the listed paths. Returns 1, after
# reporting, when the reset or any stage fails; the caller aborts before a commit.
#   _step_apply_only <pathspec>...
_step_apply_only() {
  local -a only_paths=("$@")
  echo "[--only] Resetting index and staging ${#only_paths[@]} path(s)..."
  # Show what the reset below is about to discard from the index. --only's
  # contract is "reset, then stage exactly these paths", which silently
  # unstages anything pre-staged outside them -- the second half of the
  # incident this guard exists for (a prior session's staged files had to
  # be manually reconstructed because the wipe gave no warning).
  local -a _only_discard_pathspec=(".")
  local _only_p
  for _only_p in "${only_paths[@]}"; do
    _only_discard_pathspec+=(":(exclude)${_only_p}")
  done
  local -a _will_unstage=()
  local _wu_f
  while IFS= read -r _wu_f; do
    [[ -n "${_wu_f}" ]] && _will_unstage+=("${_wu_f}")
  done < <(git diff --cached --name-only -- "${_only_discard_pathspec[@]}" 2>/dev/null)
  if [[ ${#_will_unstage[@]} -gt 0 ]]; then
    echo "[--only] Currently staged but not matched by --only (will be unstaged): ${_will_unstage[*]}"
  fi
  # Empty the index so only the --only paths end up staged. With a HEAD that is
  # `git reset HEAD`; on an unborn HEAD (fresh repo, no commits) there is no HEAD to
  # reset to, but pre-staged extras must still not ride along, so drop every index
  # entry instead (worktree files are untouched). A real failure (e.g. stale
  # index.lock) must abort -- swallowing it would break the --only contract of
  # "reset, then stage exactly these paths".
  if git rev-parse --verify -q HEAD >/dev/null; then
    if ! git reset HEAD >/dev/null 2>&1; then
      err "--only: failed to reset index (stale index.lock?); aborting to avoid committing unintended files"
      return 1
    fi
  elif ! git rm --cached -r -q --ignore-unmatch -- . >/dev/null 2>&1; then
    err "--only: failed to clear the index on an unborn HEAD (stale index.lock?); aborting to avoid committing unintended files"
    return 1
  fi
  local only_path
  for only_path in "${only_paths[@]}"; do
    local staged_any=0
    # (a) Force-stage TRACKED files matching the pathspec. These are already
    # committed, so -f only matters when the path later became gitignored.
    # Scoping -f to concrete tracked paths (never the raw pathspec) means an
    # ignored *untracked* artifact under a dir/glob pathspec can never be
    # force-added alongside it -- .gitignore still protects new files.
    local tracked_match
    while IFS= read -r -d '' tracked_match; do
      if ! git add -f -- "${tracked_match}"; then
        err "Failed to stage: ${tracked_match}"
        return 1
      fi
      staged_any=1
    done < <(git ls-files -z -- "${only_path}")
    # (b) Stage untracked, non-ignored files matching the pathspec with a
    # PLAIN add (no -f), so .gitignore still blocks new artifacts. Capture
    # combined output so a genuine failure (e.g. a pathspec that matched
    # nothing) still surfaces git's actionable message; when (a) already
    # staged the tracked part, staged_any stays set and this output is
    # harmlessly discarded.
    local add_out=""
    if add_out=$(git add -- "${only_path}" 2>&1); then
      staged_any=1
    fi
    if [[ ${staged_any} -eq 0 ]]; then
      err "Failed to stage: ${only_path}"
      [[ -n "${add_out}" ]] && err "${add_out}"
      return 1
    fi
    echo "  + ${only_path}"
  done
}

# [2] + [2.1] Unstage local-only files, verify none slipped through, then report
# the untracked files left out of this commit. Returns 1, after reporting, to abort.
#   _step_validate_local_files <untracked_check 0|1> <strict_untracked 0|1>
_step_validate_local_files() {
  local untracked_check="$1" strict_untracked="$2"
  echo "[2/6] Validating staged files..."
  unstage_local_only_files

  # Post-unstage check: verify nothing slipped through (add/modify only — deletions are allowed)
  local found_local_files=0
  local staged_files
  staged_files=$(git diff --cached --name-only --diff-filter=AM)

  local f
  while read -r f; do
    echo "[X] ERROR: '${f}' is staged (local-only file -- should not be committed)" >&2
    found_local_files=1
  done < <(echo "${staged_files}" | cgw_filter_local_files)

  if [[ ${found_local_files} -eq 1 ]]; then
    echo "Remove these files from staging: git reset HEAD <file>" >&2
    return 1
  fi

  echo "[OK] Staged files validated"
  echo ""

  # [2.1] Untracked files left out of this commit. Staging is final here (bulk
  # `git add -u`, pre-staged selection, or --only), and strict mode must refuse
  # before lint auto-fix touches anything or a commit is created.
  if [[ ${untracked_check} -eq 1 ]]; then
    _untracked_notice "${strict_untracked}" || return 1
    echo ""
  fi
}

# [3] .. [3.6] Code quality: lint/format, markdown lint, congruence guard, staged checks.
# Returns 1, after reporting, to abort the commit. Takes the staging snapshots and
# decisions explicitly: main() locals are not visible to script-level functions.
#   _step_code_quality <skip_lint> <skip_md_lint> <non_interactive> <effective_staged_only>
#                      <only_count> <originally_staged_files> <partially_staged_files>
# Deliberately no typecheck here. Every check in this block is scoped to the
# staged files (see cgw_staged_files_for_lint / cgw_validated_path_set
# below); a typechecker has no honest staged-scoped form -- it resolves
# imports across the whole project. Running it whole-repo would let an
# untouched file's pre-existing type error block an unrelated commit, and
# would pull every repo path into cgw_validated_path_set, turning the [3.5]
# congruence guard below into an indiscriminate re-stager. Typecheck is
# advisory at commit time via hooks/pre-commit and BLOCKING at push time via
# check_lint.sh / push_validated.sh.
_step_code_quality() {
  local skip_lint="$1" skip_md_lint="$2" non_interactive="$3" effective_staged_only="$4"
  local only_count="$5" originally_staged_files="$6" partially_staged_files="$7"
  echo "[3/6] Checking code quality..."

  if [[ ${skip_lint} -eq 1 ]]; then
    echo "[skip-lint] Lint gate BYPASSED for this commit -- code + markdown checks not run"
    echo "  (the gate exists to keep CI green; prefer fixing lint over skipping it)"
  else
    # Scope code-quality checks to the staged files being committed. A bare call
    # scans the whole repo, so an unrelated file's lint error blocks the commit
    # and (worse) non-interactive auto-fix rewrites files outside the commit.
    local -a staged_lint=()
    local lint_f
    while IFS= read -r lint_f; do
      [[ -n "${lint_f}" ]] && staged_lint+=("${lint_f}")
    done < <(cgw_staged_files_for_lint)

    local lint_error=0 format_error=0
    if [[ ${#staged_lint[@]} -eq 0 ]]; then
      echo "  (code quality checks skipped -- no staged files matching ${CGW_LINT_EXTENSIONS:-*.py})"
    else
      cgw_run_lint_check "${staged_lint[@]}" || lint_error=1
      cgw_run_format_check "${staged_lint[@]}" || format_error=1
    fi

    local python_lint_error=$((lint_error | format_error))

    if [[ ${python_lint_error} -eq 1 ]]; then
      echo "[!] Code quality errors detected"
      if [[ ${non_interactive} -eq 1 ]]; then
        echo "[Non-interactive] Auto-fixing code quality issues..."
        _fix_restage_recheck lint "${originally_staged_files}" "${partially_staged_files}" "${staged_lint[@]}" || return 1
      else
        read -rp "Auto-fix code quality issues? (yes/no/skip): " fix_lint
        case "${fix_lint}" in
          yes | y)
            _fix_restage_recheck lint "${originally_staged_files}" "${partially_staged_files}" "${staged_lint[@]}" || return 1
            ;;
          skip | s)
            echo "[!] Proceeding with code quality warnings (CI may flag these)"
            ;;
          *)
            echo "Commit cancelled -- fix code quality errors first"
            return 1
            ;;
        esac
      fi
    else
      echo "[OK] Code quality checks passed"
    fi

    # Markdown lint step (skipped if --skip-md-lint or CGW_MARKDOWNLINT_CMD not set).
    # Scope to staged *.md only — a code-only commit must not be blocked by a
    # markdown violation in an unrelated file elsewhere in the repo. Local-only
    # files (CLAUDE.md/MEMORY.md) are already unstaged above, so they won't appear.
    if [[ ${skip_md_lint} -eq 0 ]]; then
      local -a staged_md=()
      local md_f
      while IFS= read -r md_f; do
        [[ -n "${md_f}" ]] && staged_md+=("${md_f}")
      done < <(cgw_staged_files_for_md)

      if [[ ${#staged_md[@]} -eq 0 ]]; then
        echo "  (markdown lint skipped -- no staged .md files)"
      else
        local md_lint_error=0
        cgw_run_markdownlint_check "${staged_md[@]}"
        local _md_check_status=$?

        if [[ ${_md_check_status} -eq 2 ]]; then
          echo "[!] Markdown lint tool failed to execute (environment/runtime failure, not markdown formatting errors)."
          echo "    Log details available in: ${logfile}"
          if [[ ${non_interactive} -eq 1 ]]; then
            echo "    [Non-interactive] Skipping markdown check and proceeding with commit."
            skip_md_lint=1
          else
            if cgw_confirm "Proceed with commit despite markdown tool failure?" --default yes; then
              echo "[!] Proceeding with commit (markdown check bypassed)"
              skip_md_lint=1
            else
              echo "Commit cancelled -- fix markdown tool runtime error first"
              return 1
            fi
          fi
        elif [[ ${_md_check_status} -eq 1 ]]; then
          md_lint_error=1
        fi

        if [[ ${md_lint_error} -eq 1 ]]; then
          echo "[!] Markdown lint errors detected"
          if [[ ${non_interactive} -eq 1 ]]; then
            echo "[Non-interactive] Auto-fixing markdown lint issues..."
            _fix_restage_recheck md "${originally_staged_files}" "${partially_staged_files}" "${staged_md[@]}" || return 1
          else
            read -rp "Auto-fix markdown lint issues? (yes/no/skip): " fix_md_lint
            case "${fix_md_lint}" in
              yes | y)
                _fix_restage_recheck md "${originally_staged_files}" "${partially_staged_files}" "${staged_md[@]}" || return 1
                ;;
              skip | s)
                echo "[!] Proceeding with markdown lint warnings (CI may flag these)"
                ;;
              *)
                echo "Commit cancelled -- fix markdown lint errors first"
                return 1
                ;;
            esac
          fi
        elif [[ ${_md_check_status} -eq 0 ]]; then
          echo "[OK] Markdown lint checks passed"
        fi
      fi
    else
      echo "  (markdown lint skipped -- --skip-md-lint)"
    fi

    # [3.5] Congruence guard -- the checks above validated the WORKING TREE,
    # `git commit` records the INDEX; see _congruence_guard. Whole-file staging
    # intent: bulk/--all (effective_staged_only==0) or --only <paths>.
    local whole_file_intent=0
    if [[ ${effective_staged_only} -eq 0 || ${only_count} -gt 0 ]]; then
      whole_file_intent=1
    fi
    _congruence_guard "${skip_md_lint}" "${whole_file_intent}" || return 1

    # [3.6] Project gates scoped by staged path (CGW_STAGED_CHECKS), run after
    # the guard so they see the final index. A failure blocks the commit;
    # --skip-lint is the bypass.
    if ! cgw_run_staged_checks; then
      echo "Commit cancelled -- fix the failing staged check (or --skip-lint to bypass)"
      return 1
    fi
  fi
}

# [5] Prints git's prepared merge message (MERGE_MSG) with its comment block stripped,
# the same way `git commit` does; prints nothing when there is none.
# A merge in progress has a message prepared by git already (MERGE_MSG) --
# don't force the caller to author one. Strip the "# Conflicts:" comment
# block the same way `git commit` itself does before using it verbatim.
# git rev-parse --git-path also resolves correctly inside a worktree.
_merge_prepared_message() {
  local merge_msg_path
  merge_msg_path="$(git rev-parse --git-path MERGE_MSG 2>/dev/null)"
  if [[ -n "${merge_msg_path}" ]] && [[ -f "${merge_msg_path}" ]]; then
    git stripspace --strip-comments <"${merge_msg_path}"
  fi
}

# [5] Validate the commit message: required, conventional format (merge conclusions and
# freeform branches exempt), subject length. Returns 1 to abort (exit 1), 2 to stop
# cleanly (exit 0: the user cancelled).
#   _step_validate_message <commit_msg> <merge_in_progress 0|1> <current_branch>
_step_validate_message() {
  local commit_msg="$1" merge_in_progress="$2" current_branch="$3"

  if [[ -z "${commit_msg}" ]]; then
    err "Commit message required"
    echo "Usage: ./scripts/git/commit_enhanced.sh \"feat: Your message\"" >&2
    if [[ ${merge_in_progress} -eq 1 ]]; then
      echo "During a merge you may omit it to use git's prepared merge message." >&2
    fi
    echo "Types: feat fix docs chore test refactor style perf build ci revert (+ extras in .cgw.conf)" >&2
    return 1
  fi

  # A merge conclusion (MERGE_HEAD present) is exempt from the conventional-
  # format check and the freeform check, the same way hooks/pre-push already
  # exempts merge commits by parent count. A merge commit's subject describes
  # what was merged ("Merge X into Y"), not a change type -- there is no
  # sensible "type:" prefix to require, whether the message came from git's
  # prepared MERGE_MSG above or was passed explicitly to override it.
  local _merge_conclusion=0
  if [[ ${merge_in_progress} -eq 1 ]]; then
    _merge_conclusion=1
    echo "  [i] Merge commit; conventional format not enforced (pre-push exempts merge commits too)"
  fi

  # A freeform branch (CGW_FREEFORM_MESSAGE_BRANCHES) answers to another
  # project's commit-message style -- e.g. an upstream PR branch. Skip the
  # conventional-format check and the hard subject-length cap on it, but
  # still run CGW_FREEFORM_MESSAGE_CHECK when configured (the target
  # project's own gate, e.g. its commit-msg hook) so the branch is not left
  # with no message gate at all. CGW_SOURCE_BRANCH, CGW_TARGET_BRANCH, and
  # CGW_PROTECTED_BRANCHES are guard-proof: cgw_branch_is_freeform never
  # exempts them even if a glob matches, so an overbroad pattern like "*"
  # cannot silently turn off enforcement on the branches CGW protects.
  local _freeform=0
  if [[ ${_merge_conclusion} -eq 1 ]]; then
    : # exempted above; skip both the freeform and conventional-format checks
  else
    cgw_commit_message_mode "${current_branch}"
    if [[ "${CGW_MSG_MODE}" == "freeform" ]]; then
      _freeform=1
      echo "  [i] ${current_branch} matches CGW_FREEFORM_MESSAGE_BRANCHES; conventional format not enforced"
    elif [[ ${CGW_MSG_GLOB_IGNORED} -eq 1 ]]; then
      echo "  [i] ${current_branch} is a protected/source/target branch; CGW_FREEFORM_MESSAGE_BRANCHES ignored"
    fi
    local _msg_rc=0
    cgw_check_commit_message "${commit_msg}" || _msg_rc=$?
    case ${_msg_rc} in
      0) ;;
      1)
        err "Commit message rejected by CGW_FREEFORM_MESSAGE_CHECK"
        return 1
        ;;
      *)
        echo "[!] WARNING: Message doesn't follow conventional format"
        echo "  Configured types: ${CGW_ALL_PREFIXES//|/, }"
        if ! cgw_confirm "Continue anyway?" --non-interactive abort; then
          echo "Commit cancelled"
          return 2
        fi
        ;;
    esac
    if ! cgw_amend_message_ok "${commit_msg}" "${CGW_MSG_MODE}"; then
      err_tee "[ERROR] No commit made: an amend! commit needs its target's new message as the body"
      err_tee "  --autosquash replaces the target's whole message with the body. Pass --body \"<type>: <subject>\","
      err_tee "  or use fixup! to keep the target's message."
      return 1
    fi
  fi

  # Commit subject length (Pro Git §"Commit Guidelines" recommends ~50 chars
  # for the summary line after the prefix; git log --oneline / GitHub UI
  # commonly truncate around 72). Soft threshold: advisory tip, non-blocking.
  # Hard threshold: blocks via cgw_confirm (non-interactive: abort) unless
  # CGW_ENFORCE_SUBJECT_LENGTH=0. On a freeform branch the hard cap is
  # advisory only (a tip, never a block) -- the target project's own style
  # sets the real limit, and CGW_FREEFORM_MESSAGE_CHECK is the place to
  # enforce it if desired.
  # NOTE: how the length is measured (first line only, prefix stripped or
  # not) is owned by cgw_commit_subject_length in _common.sh. A freeform
  # branch or a merge conclusion has no "type:" prefix, so it measures whole.
  local _summary_scope="prefixed"
  if [[ ${_freeform} -eq 1 ]] || [[ ${_merge_conclusion} -eq 1 ]]; then
    _summary_scope="whole"
  fi
  local _summary_len
  _summary_len=$(cgw_commit_subject_length "${commit_msg}" "${_summary_scope}")
  if [[ ${_summary_len} -gt ${CGW_COMMIT_SUBJECT_SOFT_LEN} ]]; then
    if [[ ${_summary_len} -gt ${CGW_COMMIT_SUBJECT_HARD_LEN} ]] && [[ ${_freeform} -eq 0 ]] && [[ ${_merge_conclusion} -eq 0 ]]; then
      echo "[!] Subject after prefix is ${_summary_len} chars, over the ${CGW_COMMIT_SUBJECT_HARD_LEN}-char hard cap (Pro Git recommends ~${CGW_COMMIT_SUBJECT_SOFT_LEN})"
      echo "  Move detail into the commit body instead of a long summary line."
      if [[ "${CGW_ENFORCE_SUBJECT_LENGTH}" == "1" ]]; then
        # Non-interactive: refuse with its own [ERROR] on stderr. cgw_confirm's
        # generic abort line ("requires confirmation -- run the command in your
        # own terminal") did not say that no commit was made or why, and agents
        # read the stop as a silent failure.
        if [[ "${CGW_NON_INTERACTIVE:-0}" == "1" ]]; then
          err_tee "[ERROR] No commit made: the subject after the prefix is ${_summary_len} chars, over the ${CGW_COMMIT_SUBJECT_HARD_LEN}-char hard cap"
          err_tee "  Shorten the subject and put the detail in the body (--body <text> or --body-file <path>),"
          err_tee "  or set CGW_ENFORCE_SUBJECT_LENGTH=0 to make the cap advisory."
          return 1
        fi
        if ! cgw_confirm "Commit with an oversized subject line anyway?"; then
          echo "Commit cancelled"
          return 2
        fi
      fi
    elif [[ ${_freeform} -eq 1 ]]; then
      echo "[!] Tip: subject is ${_summary_len} chars (target project's style; not enforced here)"
    elif [[ ${_merge_conclusion} -eq 1 ]]; then
      echo "[!] Tip: merge subject is ${_summary_len} chars (not enforced for merge commits)"
    else
      echo "[!] Tip: subject after prefix is ${_summary_len} chars (Pro Git recommends ≤${CGW_COMMIT_SUBJECT_SOFT_LEN})"
    fi
  fi
}

main() {
  local non_interactive=0
  local skip_lint=0
  local skip_md_lint=0
  local staged_only=0
  local all_flag=0
  local only_paths=()
  local commit_msg_param=""
  # Body paragraphs from --body / --body-file, in the order given.
  local -a body_parts=()
  local _body_text body_from_stdin=0
  # Signing: -1 = unset (use CGW_SIGN_COMMITS), 0 = off, 1 = on
  local sign_flag=-1
  local untracked_check=1
  local strict_untracked=0

  # No TTY on stdin already set CGW_NON_INTERACTIVE=1 in _config.sh (ADR-0008).

  # CGW_* environment variable overrides
  [[ "${CGW_NON_INTERACTIVE:-0}" == "1" ]] && non_interactive=1
  [[ "${CGW_STAGED_ONLY:-0}" == "1" ]] && staged_only=1
  [[ "${CGW_ALL:-0}" == "1" ]] && all_flag=1
  [[ "${CGW_NO_VENV:-0}" == "1" ]] && SKIP_VENV=1
  [[ "${CGW_SKIP_LINT:-0}" == "1" ]] && skip_lint=1 && skip_md_lint=1
  [[ "${CGW_SKIP_MD_LINT:-0}" == "1" ]] && skip_md_lint=1
  [[ "${CGW_UNTRACKED_CHECK:-1}" == "0" ]] && untracked_check=0
  [[ "${CGW_STRICT_UNTRACKED:-0}" == "1" ]] && strict_untracked=1

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help | -h)
        _usage
        exit 0
        ;;
      --non-interactive)
        non_interactive=1
        cgw_set_non_interactive
        shift
        ;;
      --skip-lint)
        skip_lint=1
        skip_md_lint=1
        shift
        ;;
      --skip-md-lint)
        skip_md_lint=1
        shift
        ;;
      --interactive)
        # Undo _config.sh's no-TTY auto-detection (ADR-0008) for cgw_confirm too,
        # not just this script's own read -p prompts.
        non_interactive=0
        CGW_NON_INTERACTIVE=0
        shift
        ;;
      --staged-only)
        staged_only=1
        shift
        ;;
      --all)
        all_flag=1
        shift
        ;;
      --only)
        if [[ -z "${2:-}" ]] || [[ "${2:0:2}" == "--" ]]; then
          echo "[ERROR] --only requires a pathspec argument" >&2
          exit 1
        fi
        only_paths+=("$2")
        shift 2
        ;;
      --no-venv)
        SKIP_VENV=1
        CGW_NO_VENV=1
        shift
        ;;
      --strict-untracked)
        strict_untracked=1
        shift
        ;;
      --no-untracked-check)
        untracked_check=0
        shift
        ;;
      --sign)
        sign_flag=1
        shift
        ;;
      --no-sign)
        sign_flag=0
        shift
        ;;
      --body)
        # A value that looks like a flag is refused like --only does: in
        # `--body --only x "msg"` the flag would otherwise become the body.
        # A paragraph that really starts with -- goes through --body-file.
        if [[ $# -lt 2 ]] || [[ "${2:0:2}" == "--" ]]; then
          echo "[ERROR] --body requires a text argument" >&2
          exit 1
        fi
        if [[ -z "${2//[[:space:]]/}" ]]; then
          echo "[ERROR] --body text is empty" >&2
          exit 1
        fi
        body_parts+=("$2")
        shift 2
        ;;
      --body-file)
        if [[ $# -lt 2 ]] || [[ -z "$2" ]] || [[ "${2:0:2}" == "--" ]]; then
          echo "[ERROR] --body-file requires a path argument (- reads stdin)" >&2
          exit 1
        fi
        if [[ "$2" == "-" ]]; then
          # stdin can be read one time only: a second `-` would read nothing
          # and fail as "the body is empty", which hides the real cause.
          if [[ ${body_from_stdin} -eq 1 ]]; then
            echo "[ERROR] --body-file - given twice: stdin is read one time only" >&2
            exit 1
          fi
          body_from_stdin=1
        fi
        _body_text="$(_read_body_file "$2")" || exit 1
        body_parts+=("${_body_text}")
        shift 2
        ;;
      --*)
        echo "[ERROR] Unknown flag: $1" >&2
        exit 1
        ;;
      -m)
        # git muscle memory: there is no -m flag, the message is the one
        # positional argument. Without this branch `-m` was stored as the
        # message and the real one then failed as an "extra positional",
        # with advice about --only that does not apply.
        echo "[ERROR] there is no -m flag: pass the message as the one quoted positional argument" >&2
        echo "  e.g. ./scripts/git/commit_enhanced.sh \"feat: msg\"" >&2
        echo "  For a body (a second git -m), use --body <text> or --body-file <path>" >&2
        exit 1
        ;;
      *)
        # A second bare positional used to silently overwrite the first --
        # the classic victim being `--only path1 path2 "msg"`, where path2
        # became a briefly held "commit message" and was then dropped without
        # any warning. Fail loudly instead.
        if [[ -n "${commit_msg_param}" ]]; then
          echo "[ERROR] Unexpected extra positional argument: $1" >&2
          echo "  Already have a commit message: \"${commit_msg_param}\"" >&2
          echo "  The commit message must be ONE quoted argument. To stage several paths," >&2
          echo "  repeat --only per path:" >&2
          echo "    ./scripts/git/commit_enhanced.sh --only path1 --only path2 \"feat: msg\"" >&2
          exit 1
        fi
        commit_msg_param="$1"
        shift
        ;;
    esac
  done

  # --body-file - drains stdin during parsing, so in an interactive run every
  # later cgw_confirm prompt would read EOF, deny, and cancel the commit.
  if [[ ${body_from_stdin} -eq 1 ]] && [[ "${CGW_NON_INTERACTIVE:-0}" != "1" ]]; then
    echo "[ERROR] --body-file - reads stdin, which an interactive run needs for its prompts" >&2
    echo "  Use --body-file <path>, or run with --non-interactive" >&2
    exit 1
  fi
  # The pipe held the commit body, not answers: cgw_confirm must not report one as
  # ignored (_CGW_NI_NO_TTY is set by _config.sh, ADR-0008).
  # shellcheck disable=SC2034 # read by cgw_confirm in _common.sh
  [[ ${body_from_stdin} -eq 1 ]] && _CGW_NI_NO_TTY=0

  init_logging "commit_enhanced"
  ensure_no_stale_index_lock || exit 1

  if [[ -z "${logfile}" ]] || [[ -z "${reportfile}" ]]; then
    err "Failed to initialize logging"
    exit 1
  fi

  {
    echo "========================================="
    echo "Enhanced Commit Workflow Log"
    echo "========================================="
    echo "Start Time: $(date)"
    echo "Branch: $(git branch --show-current)"
    echo ""
  } >"${logfile}"

  log_message "=== Enhanced Commit Workflow ===" "${logfile}"
  log_message "" "${logfile}"

  cd "${PROJECT_ROOT}" || {
    err "Cannot find project root"
    exit 1
  }

  # Get Python path (best-effort, ruff may be in PATH)
  get_python_path 2>/dev/null || true

  local current_branch
  current_branch=$(git branch --show-current)
  echo "Current branch: ${current_branch}"
  echo ""

  # [1] Check for uncommitted changes
  echo "[1/6] Checking for changes..."

  # Apply --only: reset index and stage only the listed paths
  if [[ ${#only_paths[@]} -gt 0 ]]; then
    _step_apply_only "${only_paths[@]}" || exit 1
    # --only implies staged-only semantics
    staged_only=1
    echo ""
  fi

  git diff --quiet
  local has_unstaged=$?
  git diff --cached --quiet
  local has_staged=$?

  # A merge in progress (MERGE_HEAD present) must still be concluded even when
  # the resolved index happens to be byte-identical to HEAD -- e.g. conflict
  # resolution that kept "our" side on every conflicting hunk. The commit
  # below still needs to run: it records a real two-parent merge commit and
  # clears MERGE_HEAD, regardless of whether the tree itself changed.
  local merge_head_path merge_in_progress=0
  merge_head_path="$(git rev-parse --git-path MERGE_HEAD 2>/dev/null)"
  [[ -n "${merge_head_path}" && -f "${merge_head_path}" ]] && merge_in_progress=1

  # A body with no subject is known now, outside a merge: refuse it before the
  # staging and lint steps run. (In a merge the body follows git's prepared
  # merge message.) A whitespace-only subject counts as none: git drops its blank
  # lines, and the first body line would become the subject.
  if [[ ${#body_parts[@]} -gt 0 ]] && [[ -z "${commit_msg_param//[[:space:]]/}" ]] && [[ ${merge_in_progress} -eq 0 ]]; then
    err "--body / --body-file add a body only: the subject is still the positional message"
    echo "Usage: ./scripts/git/commit_enhanced.sh \"feat: Your message\" --body \"Detail.\"" >&2
    exit 1
  fi

  # An "amend! <subject>" commit may change the message only: --autosquash
  # replaces the target's message with this commit's body and applies its
  # (empty) diff. It is made with --allow-empty below only when the run selects
  # no content: no --only, nothing staged, and a clean tree or --staged-only.
  # An amend! run that selects paths (or pre-stages a file the local-only check
  # then drops) asked for content, so an empty result still fails as before.
  # _step_validate_message still requires the body. Every other subject with
  # nothing to commit stops here, as before. (In a merge the subject is git's
  # merge message, never an amend! one.)
  local message_only_amend=0
  if [[ ${merge_in_progress} -eq 0 ]] && [[ ${#only_paths[@]} -eq 0 ]] && [[ ${has_staged} -eq 0 ]] &&
    [[ ${has_unstaged} -eq 0 || ${staged_only} -eq 1 ]] &&
    [[ "$(cgw_commit_subject "${commit_msg_param}")" == "amend! "* ]]; then
    message_only_amend=1
  fi

  if [[ ${has_unstaged} -eq 0 ]] && [[ ${has_staged} -eq 0 ]]; then
    if [[ ${merge_in_progress} -eq 1 ]]; then
      echo "[!] Merge in progress; resolved tree matches HEAD -- concluding merge commit"
    elif [[ ${message_only_amend} -eq 1 ]]; then
      echo "[i] No changes to commit; making a message-only amend! commit"
    else
      echo "[!] No changes to commit"
      # Nothing to refuse here, but a lone new file is the classic "why is
      # there nothing to commit" case -- say so (warning only, even in strict).
      [[ ${untracked_check} -eq 1 ]] && _untracked_notice 0
      exit 0
    fi
  fi

  # Determine effective staging mode.
  # Safe default: if user pre-staged anything AND has unstaged changes,
  # respect their selection (implicit --staged-only). --all overrides.
  local effective_staged_only
  effective_staged_only=$(_effective_staged_only "${staged_only}" "${all_flag}" "${has_staged}" "${has_unstaged}")
  if [[ "${effective_staged_only}" == "auto" ]]; then
    effective_staged_only=1
    echo ""
    echo "===================================================================="
    echo "[!] PRE-STAGED FILES DETECTED + UNSTAGED CHANGES PRESENT"
    echo "===================================================================="
    echo "Committing pre-staged files ONLY. The following unstaged changes"
    echo "will NOT be included in this commit:"
    echo ""
    git diff --name-status | while IFS= read -r line; do printf '  %s\n' "${line}"; done
    echo ""
    echo "To include everything, re-run with --all (or CGW_ALL=1)."
    echo "===================================================================="
    echo ""
  fi

  if [[ ${has_unstaged} -ne 0 ]] && [[ ${effective_staged_only} -eq 0 ]]; then
    echo "Unstaged changes detected:"
    git diff --name-status
    echo ""

    # CGW_REQUIRE_EXPLICIT_STAGING=1: an unattended run never sweeps every tracked change into
    # the commit -- in a shared checkout that picks up other sessions' edits (Pro Git p.37-38:
    # `commit -a` stages everything tracked). The caller names the paths or passes --all.
    if [[ "${CGW_REQUIRE_EXPLICIT_STAGING:-0}" == "1" && ${non_interactive} -eq 1 && ${all_flag} -eq 0 ]]; then
      echo "[X] CGW_REQUIRE_EXPLICIT_STAGING=1: refusing to auto-stage all tracked changes" >&2
      echo "    Choose what goes into this commit:" >&2
      echo "      --only <path> (repeatable)          stage exactly these paths" >&2
      echo "      git add <paths> && --staged-only    commit what you staged" >&2
      echo "      --all                               stage every tracked change (explicit)" >&2
      exit 1
    fi

    if cgw_confirm "Stage all tracked changes?" --non-interactive accept; then
      git add -u
      unstage_local_only_files
      if git diff --cached --quiet && [[ ${merge_in_progress} -eq 0 ]]; then
        echo "[OK] Changes staged"
        echo "[!] No changes to commit (tracked changes were in local-only files and were excluded)"
        exit 0
      fi
      echo "[OK] Changes staged"
    else
      echo "Please stage changes manually: git add <files>"
      exit 1
    fi
  elif [[ ${effective_staged_only} -eq 1 ]]; then
    echo "[staged-only] Committing pre-staged files only"
  fi
  echo ""

  # Snapshot the staged-file set now that staging is final for this run (the
  # bulk `git add -u` above, or the user's own pre-staging in staged-only /
  # --only mode). _restage_after_fix replays THIS list rather than issuing a
  # fresh `git add -u` -- a fresh sweep would also pick up any file a
  # concurrent process modified in the gap between here and the auto-fix.
  local originally_staged_files
  originally_staged_files=$(git diff --cached --name-only)

  # Snapshot which of those are PARTIALLY staged -- index differs from the
  # working tree, the moral equivalent of `git add -p` picking one hunk.
  # _restage_after_fix must never promote these whole; see
  # cgw_staged_paths_diverging_from_index.
  local partially_staged_files
  partially_staged_files=$(cgw_staged_paths_diverging_from_index)

  # [2] Validate staged files -- unstage and verify local-only files
  _step_validate_local_files "${untracked_check}" "${strict_untracked}" || exit 1

  # [2.5] Whitespace check (non-blocking -- warns but does not abort)
  if git diff --cached --check >/dev/null 2>&1; then
    : # no whitespace issues
  else
    echo "[WARN] Whitespace issues detected in staged files:" | tee -a "${logfile}"
    git diff --cached --check 2>&1 | head -20 | tee -a "${logfile}"
    echo "  (continuing -- fix with: git diff --cached --check)" | tee -a "${logfile}"
    echo ""
  fi

  _step_code_quality "${skip_lint}" "${skip_md_lint}" "${non_interactive}" "${effective_staged_only}" \
    "${#only_paths[@]}" "${originally_staged_files}" "${partially_staged_files}" || exit 1
  echo ""

  # [4] Show staged changes
  echo "[4/6] Staged changes:"
  echo "===================================="
  git diff --cached --name-status
  echo "===================================="
  echo ""

  local staged_count
  staged_count=$(git diff --cached --name-only | wc -l)
  echo "Files to commit: ${staged_count}"
  echo ""

  # [5] Get commit message
  echo "[5/6] Commit message..."

  local commit_msg="${commit_msg_param}"

  if [[ -z "${commit_msg}" ]] && [[ ${merge_in_progress} -eq 1 ]]; then
    commit_msg="$(_merge_prepared_message)"
    if [[ -n "${commit_msg}" ]]; then
      echo "  [i] Merge in progress; using git's prepared merge message"
    fi
  fi

  # --body / --body-file: append the body after one blank line. The checks in
  # _step_validate_message read the subject line only (format and length), and
  # CGW_FREEFORM_MESSAGE_CHECK gets the whole message, as a commit-msg hook does.
  # git commit -m keeps the line breaks; its whitespace cleanup only drops
  # trailing spaces and collapses repeated blank lines.
  if [[ ${#body_parts[@]} -gt 0 ]]; then
    if [[ -z "${commit_msg//[[:space:]]/}" ]]; then
      err "--body / --body-file add a body only: the subject is still the positional message"
    else
      commit_msg+=$'\n\n'"$(_join_body "${body_parts[@]}")"
    fi
  fi

  _step_validate_message "${commit_msg}" "${merge_in_progress}" "${current_branch}" || exit $((${?} == 2 ? 0 : 1))

  echo "Commit message: ${commit_msg}"
  echo ""

  # [6] Create commit
  echo "[6/6] Creating commit..."

  echo "[!] Branch verification: you are committing to: ${current_branch}"
  if ! cgw_confirm "Is this the correct branch?" --non-interactive accept; then
    echo "Switch to correct branch first: git checkout <branch-name>"
    exit 0
  fi
  if ! cgw_confirm "Proceed with commit?" --non-interactive accept; then
    echo "Commit cancelled"
    exit 0
  fi

  # Resolve signing: --sign/--no-sign override; else fall back to CGW_SIGN_COMMITS.
  # We only ADD -S; we never pass --no-gpg-sign (respect git's commit.gpgsign config).
  local _do_sign=0
  if [[ "${sign_flag}" -eq 1 ]]; then
    _do_sign=1
  elif [[ "${sign_flag}" -lt 0 ]] && [[ "${CGW_SIGN_COMMITS:-0}" == "1" ]]; then
    _do_sign=1
  fi

  local -a _commit_cmd=(git commit -m "${commit_msg}")
  [[ "${_do_sign}" -eq 1 ]] && _commit_cmd=(git commit -S -m "${commit_msg}")
  # A merge conclusion whose STAGED tree is byte-identical to HEAD (every
  # conflict resolved toward "ours") has nothing for plain `git commit` to
  # see -- it would refuse with "nothing to commit" and, worse, silently
  # drop MERGE_HEAD without ever recording the merge. --allow-empty forces
  # the two-parent merge commit through in that case. Only has_staged (not
  # has_unstaged) matters here: this commit only ever records the index, so
  # unrelated dirty working-tree files elsewhere are irrelevant to whether
  # *this* commit would be empty.
  if [[ ${merge_in_progress} -eq 1 ]] && [[ ${has_staged} -eq 0 ]]; then
    _commit_cmd+=(--allow-empty)
  fi
  # A message-only amend! commit (see message_only_amend above): the run
  # selected no content, so the index still matches HEAD.
  if [[ ${message_only_amend} -eq 1 ]] && git diff --cached --quiet; then
    echo "[i] Message-only amend! commit: no file changes; --autosquash replaces the target's message"
    _commit_cmd+=(--allow-empty)
  fi

  if cgw_run_with_lock_retry "${_commit_cmd[@]}"; then
    echo ""
    echo "===================================="
    echo "[OK] COMMIT SUCCESSFUL"
    echo "===================================="
    echo ""
    echo "Commit: $(git log -1 --oneline)"
    echo "Branch: ${current_branch}"
    echo "Files:  ${staged_count}"
    if [[ ${skip_lint} -eq 1 ]]; then
      echo ""
      echo "[skip-lint] Lint gate was bypassed for this commit -- CI may still flag it"
    fi
    echo ""
    echo "Next steps:"
    if [[ "${current_branch}" == "${CGW_SOURCE_BRANCH}" ]]; then
      echo "  - Continue development"
      echo "  - When ready: ./scripts/git/merge_with_validation.sh --dry-run"
    else
      echo "  - Push: ./scripts/git/push_validated.sh"
    fi

    generate_analysis_report
  else
    err "Commit failed -- check output above"
    exit 1
  fi

  exit 0
}

main "$@"
