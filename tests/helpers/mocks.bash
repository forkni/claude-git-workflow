#!/usr/bin/env bash
# tests/helpers/mocks.bash - Mock external tools for CGW integration tests
# Usage: load '../helpers/mocks'  (from within a .bats file)

# Each install_mock_* function:
#   1. Creates a fake executable in $MOCK_BIN_DIR
#   2. Prepends $MOCK_BIN_DIR to $PATH

# ── Shared bin dir ─────────────────────────────────────────────────────────────

setup_mock_bin() {
  MOCK_BIN_DIR="${TEST_TMPDIR}/mock-bin"
  export MOCK_BIN_DIR
  mkdir -p "${MOCK_BIN_DIR}"
  export PATH="${MOCK_BIN_DIR}:${PATH}"

  # Bash caches the path of every command it has run, so on Linux a shim
  # written here after the real `git`/`timeout` already ran is never found
  # (Windows/MSYS hides this). Turn the cache off for the whole test instead
  # of a `hash -r` after each chmod.
  set +h

  # This dir only shadows PATH for names it explicitly mocks -- a real npx
  # from the host/CI runner (e.g. GitHub Actions' preinstalled Node.js) is
  # still resolvable, and _cgw_detect_markdownlint()'s npx fallback would
  # invoke it for real: a live, network-dependent `npx --yes markdownlint-cli2`
  # call from inside a test. Disable the fallback by default so integration
  # tests get deterministic (empty) auto-detection unless a test explicitly
  # opts in via CGW_MARKDOWNLINT_CMD/install_mock_markdownlint or re-enables
  # this and installs install_mock_npx.
  export CGW_MARKDOWNLINT_NPX_FALLBACK=0
}

# ── Lint mock ──────────────────────────────────────────────────────────────────

# install_mock_lint
# Creates a fake `ruff` that exits with $MOCK_LINT_EXIT (default 0).
# Output is written to $MOCK_BIN_DIR/ruff.log on each call.
install_mock_lint() {
  local exit_code="${MOCK_LINT_EXIT:-0}"
  cat > "${MOCK_BIN_DIR}/ruff" << EOF
#!/usr/bin/env bash
echo "mock ruff \$*" >> "${MOCK_BIN_DIR}/ruff.log"
exit ${exit_code}
EOF
  chmod +x "${MOCK_BIN_DIR}/ruff"
}

# install_mock_lint_with_errors
# Creates a fake `ruff` that exits 1 and prints lint-style diagnostic lines.
install_mock_lint_with_errors() {
  cat > "${MOCK_BIN_DIR}/ruff" << 'EOF'
#!/usr/bin/env bash
echo "src/foo.py:10:5: E501 line too long"
echo "src/foo.py:22:1: F401 unused import"
exit 1
EOF
  chmod +x "${MOCK_BIN_DIR}/ruff"
}

# install_mock_lint_full_format
# Creates a fake `ruff` that exits 1 and prints ONE diagnostic in ruff's "full"
# output format (the default since ruff 0.5): the location is on an indented
# " --> path:line:col" line, not on the diagnostic line itself, so the
# concise-shaped "file:line:col:" pattern never matches it. Output copied from
# ruff 0.14.10 for `print(any(l for l in x))` (E741).
install_mock_lint_full_format() {
  cat > "${MOCK_BIN_DIR}/ruff" << 'EOF'
#!/usr/bin/env bash
echo 'E741 Ambiguous variable name: `l`'
echo ' --> demo.py:2:17'
echo '  |'
echo '1 | x = [1]'
echo '2 | print(any(l for l in x))'
echo '  |                 ^'
echo '  |'
echo ''
echo 'Found 1 error.'
exit 1
EOF
  chmod +x "${MOCK_BIN_DIR}/ruff"
}

# ── Typecheck mock ─────────────────────────────────────────────────────────────

# install_mock_typecheck [cmd_name]
# Creates a fake typechecker (default name: mock-typecheck) that exits with
# $MOCK_TYPECHECK_EXIT (default 0) and logs argv to $MOCK_BIN_DIR/typecheck.log.
# NOTE: the default name is deliberately NOT pyrefly/pyright/mypy/tsc --
# MOCK_BIN_DIR is prepended to PATH, and configure.sh's auto-detection probes
# those exact names (see _require_no_typechecker in helpers/setup.bash).
# Shadowing one of them would make a same-file configure test "detect" a fake
# typechecker as real.
install_mock_typecheck() {
  local cmd_name="${1:-mock-typecheck}"
  local exit_code="${MOCK_TYPECHECK_EXIT:-0}"
  cat > "${MOCK_BIN_DIR}/${cmd_name}" << EOF
#!/usr/bin/env bash
echo "mock ${cmd_name} \$*" >> "${MOCK_BIN_DIR}/typecheck.log"
exit ${exit_code}
EOF
  chmod +x "${MOCK_BIN_DIR}/${cmd_name}"
}

# install_mock_typecheck_with_errors [shape] [cmd_name]
# Fake typechecker that exits 1 and emits one diagnostic in the named tool's
# real output shape: mypy (default), pyright, tsc, pyrefly. Backs the
# CGW_TOOL_ERROR_REGEX coverage in check_lint.bats -- none of these shapes
# matches the default ruff-style file:line:col: pattern, and pyrefly's in
# particular carries no file/line on the diagnostic line at all (it is on the
# following " --> file:line:col" line, which this mock also emits).
install_mock_typecheck_with_errors() {
  local shape="${1:-mypy}"
  local cmd_name="${2:-mock-typecheck}"
  local diagnostic
  case "${shape}" in
    mypy)
      diagnostic='foo.py:10: error: Incompatible return value type  [return-value]'
      ;;
    pyright)
      diagnostic='  /repo/foo.py:10:5 - error: Cannot assign to declared type'
      ;;
    tsc)
      diagnostic='foo.ts(10,5): error TS2322: Type '"'"'x'"'"' is not assignable to type '"'"'y'"'"'.'
      ;;
    pyrefly)
      diagnostic=$'ERROR Could not find import of `foo` [import-error]\n --> foo.py:10:8'
      ;;
    *)
      echo "install_mock_typecheck_with_errors: unknown shape '${shape}'" >&2
      return 1
      ;;
  esac
  cat > "${MOCK_BIN_DIR}/${cmd_name}" << EOF
#!/usr/bin/env bash
echo "mock ${cmd_name} \$*" >> "${MOCK_BIN_DIR}/typecheck.log"
echo "${diagnostic}"
exit 1
EOF
  chmod +x "${MOCK_BIN_DIR}/${cmd_name}"
}

# ── gh CLI mock ────────────────────────────────────────────────────────────────

# install_mock_gh
# Creates a fake `gh` that:
#   - `gh auth status`  → exits $MOCK_GH_AUTH_EXIT (default 0)
#   - `gh pr create`    → exits $MOCK_GH_PR_EXIT (default 0), prints a fake PR URL
#                       (or $MOCK_GH_CREATE_OUTPUT, \r/\n escapes expanded)
#   - `gh pr view N --json F` → prints env MOCK_GH_PR_<N>_<F> (else MOCK_GH_PR_<F>), F upper-cased,
#                               e.g. MOCK_GH_PR_43_BASEREFNAME. Defaults: state=OPEN,
#                               baseRefName=main, headRefName=feature, mergeCommit=abc1234def5678.
#                               An empty-string override is not distinguishable from unset.
#   - `gh pr merge N`   → exits $MOCK_GH_MERGE_EXIT (default 0); afterwards `pr view N state` reads
#                         $MOCK_GH_POSTMERGE_STATE (default MERGED, e.g. set QUEUED/OPEN for a merge queue)
#   - `gh pr checks N`  → exits $MOCK_GH_CHECKS_EXIT (default 0; 8 = pending, 1 = failing),
#                         printing $MOCK_GH_CHECKS_OUTPUT first (e.g. "no checks reported ...");
#                         with --watch exits $MOCK_GH_CHECKS_WATCH_EXIT (default 0), after
#                         $MOCK_GH_CHECKS_WATCH_SLEEP seconds when that is set (a watch with no end);
#                         after a --watch call, a plain call exits $MOCK_GH_CHECKS_AFTER_WATCH_EXIT
#                         when that is set (the checks completed during the watch)
#   - `gh pr view --json headRefOid` → default 1111...1; with MOCK_GH_HEAD_CATCHUP_AFTER=K the
#                         first K views return MOCK_GH_PR_HEADREFOID, later ones MOCK_GH_HEAD_CATCHUP_SHA
#   - `gh pr view --json commits` → latest commit's date (default 2020-01-01T00:00:00Z, i.e. old)
#   - `gh api ...`      → exits $MOCK_GH_API_EXIT (default 0); a `.../contents/.github/workflows` call
#                         first prints MOCK_GH_WORKFLOW_FILES (post-jq file names, one per line; default none);
#                         a `--jq .fork` call prints MOCK_GH_REPO_FORK (default false)
#   - `gh api .../actions/runs/<id>/jobs` → prints MOCK_GH_RUN_<id>_JOBS (printf '%b': post-jq TSV rows
#                         `job id, name`); exits $MOCK_GH_JOBS_EXIT (default 0)
#   - `gh api .../check-runs/<id>/annotations` → prints MOCK_GH_JOB_<id>_NOTES (printf '%b': post-jq
#                         messages, one per line); exits $MOCK_GH_NOTES_EXIT (default 0). Both read
#                         stdin to its end, as a gh that is given a pipe can do
#   - `gh workflow list` with a `startswith("dynamic/")` filter → prints MOCK_GH_DYNAMIC_WORKFLOWS
#                         (post-jq paths of GitHub-run workflows; default none)
#   - `gh run list ...` → prints MOCK_GH_RUNS (printf '%b': post-jq TSV rows, `\n`-separated);
#                         with MOCK_GH_RUNS_AFTER=K the first K lists print it, later ones
#                         MOCK_GH_RUNS_LATER; exits $MOCK_GH_RUN_LIST_EXIT (default 0)
#   - `gh workflow list` → prints MOCK_GH_WORKFLOWS (post-jq active workflow names, one per line);
#                         exits $MOCK_GH_WORKFLOWS_EXIT (default 0)
#   - `gh workflow view ... -- <name>` (name = last argument) → prints MOCK_GH_WORKFLOW_YAML_<name, non-alphanumerics as _>,
#                         else MOCK_GH_WORKFLOW_YAML (printf '%b'; default "on:\n  pull_request:");
#                         exits $MOCK_GH_WORKFLOW_VIEW_EXIT (default 0)
#   - `gh pr checks --json` → prints MOCK_GH_CHECKS_JSON (post-jq TSV rows) with the same
#                         MOCK_GH_CHECKS_JSON_AFTER / MOCK_GH_CHECKS_JSON_LATER switch
#   - `gh pr view --json headRepository,headRepositoryOwner` → MOCK_GH_PR_HEADREPOSITORY_HEADREPOSITORYOWNER
#                         (owner/name of the PR's head repo; default forkni/claude-git-workflow)
#   - `gh pr list ...`  → prints MOCK_GH_PR_LIST_STACKED (printf '%b': post-jq PR numbers,
#                         `\n`-separated; default none); exits $MOCK_GH_PR_LIST_EXIT (default 0)
#   - `gh pr list --head B --state all --repo R` (push_validated.sh) → prints MOCK_GH_PR_LIST_HEAD_<R, non-alphanumerics as _>,
#     else MOCK_GH_PR_LIST_HEAD (printf '%b': post-jq TSV rows `number state mergedAt closedAt
#     createdAt baseRefName url`, `-` for an absent time); exits MOCK_GH_PR_LIST_HEAD_EXIT_<R>, else $MOCK_GH_PR_LIST_HEAD_EXIT (default 0). With
#     MOCK_GH_PR_LIST_HEAD_JSON (gh's raw JSON array) it runs the caller's --jq through jq
#     instead (needs jq: _require_jq)
#   - All calls are logged to $MOCK_BIN_DIR/gh.log
install_mock_gh() {
  local auth_exit="${MOCK_GH_AUTH_EXIT:-0}"
  local pr_exit="${MOCK_GH_PR_EXIT:-0}"
  cat > "${MOCK_BIN_DIR}/gh" << EOF
#!/usr/bin/env bash
echo "gh \$*" >> "${MOCK_BIN_DIR}/gh.log"
if [[ "\$1" == "auth" && "\$2" == "status" ]]; then
  exit ${auth_exit}
fi
if [[ "\$1" == "pr" && "\$2" == "create" ]]; then
  # --body-file - : capture the body piped on stdin
  case " \$* " in *" --body-file - "*) cat >"${MOCK_BIN_DIR}/gh.body" ;; esac
  if [[ -n "\${MOCK_GH_CREATE_OUTPUT:-}" ]]; then printf '%b\n' "\${MOCK_GH_CREATE_OUTPUT}"; else echo "https://github.com/owner/repo/pull/42"; fi
  exit ${pr_exit}
fi
if [[ "\$1" == "pr" && "\$2" == "view" ]]; then
  n="\$3"; field=""
  while [[ \$# -gt 0 ]]; do
    [[ "\$1" == "--json" ]] && field="\$2"
    shift
  done
  upper=\$(echo "\$field" | tr 'a-z,' 'A-Z_')
  v_n="MOCK_GH_PR_\${n}_\${upper}"
  v_all="MOCK_GH_PR_\${upper}"
  val="\${!v_n:-\${!v_all:-}}"
  if [[ "\$field" == "state" && -f "${MOCK_BIN_DIR}/merged.\$n" ]]; then
    val="\${MOCK_GH_POSTMERGE_STATE:-MERGED}"
  fi
  if [[ "\$field" == "headRefOid" && -n "\${MOCK_GH_HEAD_CATCHUP_AFTER:-}" ]]; then
    c=\$(cat "${MOCK_BIN_DIR}/headviews" 2>/dev/null || echo 0)
    echo \$((c + 1)) >"${MOCK_BIN_DIR}/headviews"
    [[ \$c -ge \$MOCK_GH_HEAD_CATCHUP_AFTER ]] && val="\$MOCK_GH_HEAD_CATCHUP_SHA"
  fi
  if [[ -z "\$val" ]]; then
    case "\$field" in
      state) val=OPEN ;;
      baseRefName) val=main ;;
      headRefName) val=feature ;;
      headRefOid) val=1111111111111111111111111111111111111111 ;;
      commits) val=2020-01-01T00:00:00Z ;;
      mergeCommit) val=abc1234def5678 ;;
      headRepository,headRepositoryOwner) val=forkni/claude-git-workflow ;;
    esac
  fi
  echo "\$val"
  exit 0
fi
if [[ "\$1" == "api" && "\$*" =~ /actions/runs/([0-9]+)/jobs ]]; then
  cat >/dev/null
  v="MOCK_GH_RUN_\${BASH_REMATCH[1]}_JOBS"
  [[ -n "\${!v:-}" ]] && printf '%b\n' "\${!v}"
  exit \${MOCK_GH_JOBS_EXIT:-0}
fi
if [[ "\$1" == "api" && "\$*" =~ /check-runs/([0-9]+)/annotations ]]; then
  cat >/dev/null
  v="MOCK_GH_JOB_\${BASH_REMATCH[1]}_NOTES"
  [[ -n "\${!v:-}" ]] && printf '%b\n' "\${!v}"
  exit \${MOCK_GH_NOTES_EXIT:-0}
fi
if [[ "\$1" == "api" ]]; then
  if [[ "\$*" == *"/contents/.github/workflows"* && -n "\${MOCK_GH_WORKFLOW_FILES:-}" ]]; then printf '%b\n' "\$MOCK_GH_WORKFLOW_FILES"; fi
  if [[ "\$*" == *"--jq .fork"* ]]; then echo "\${MOCK_GH_REPO_FORK:-false}"; fi
  exit \${MOCK_GH_API_EXIT:-0}
fi
if [[ "\$1" == "run" && "\$2" == "list" ]]; then
  c=\$(cat "${MOCK_BIN_DIR}/runlists" 2>/dev/null || echo 0)
  echo \$((c + 1)) >"${MOCK_BIN_DIR}/runlists"
  out="\${MOCK_GH_RUNS:-}"
  if [[ -n "\${MOCK_GH_RUNS_AFTER:-}" && \$c -ge \$MOCK_GH_RUNS_AFTER ]]; then out="\${MOCK_GH_RUNS_LATER:-}"; fi
  [[ -n "\$out" ]] && printf '%b\n' "\$out"
  exit \${MOCK_GH_RUN_LIST_EXIT:-0}
fi
if [[ "\$1" == "workflow" && "\$2" == "list" && "\$*" == *'startswith("dynamic/")'* ]]; then
  [[ -n "\${MOCK_GH_DYNAMIC_WORKFLOWS:-}" ]] && printf '%b\n' "\$MOCK_GH_DYNAMIC_WORKFLOWS"
  exit \${MOCK_GH_WORKFLOWS_EXIT:-0}
fi
if [[ "\$1" == "workflow" && "\$2" == "list" ]]; then
  [[ -n "\${MOCK_GH_WORKFLOWS:-}" ]] && printf '%b\n' "\$MOCK_GH_WORKFLOWS"
  exit \${MOCK_GH_WORKFLOWS_EXIT:-0}
fi
if [[ "\$1" == "workflow" && "\$2" == "view" ]]; then
  [[ \${MOCK_GH_WORKFLOW_VIEW_EXIT:-0} -ne 0 ]] && exit \$MOCK_GH_WORKFLOW_VIEW_EXIT
  wf="\${@: -1}"
  v="MOCK_GH_WORKFLOW_YAML_\${wf//[^A-Za-z0-9]/_}"
  printf '%b\n' "\${!v:-\${MOCK_GH_WORKFLOW_YAML:-on:\n  pull_request:}}"
  exit 0
fi
if [[ "\$1" == "pr" && "\$2" == "checks" ]]; then
  case " \$* " in
    *" --json "*)
      c=\$(cat "${MOCK_BIN_DIR}/checkviews" 2>/dev/null || echo 0)
      echo \$((c + 1)) >"${MOCK_BIN_DIR}/checkviews"
      out="\${MOCK_GH_CHECKS_JSON:-}"
      if [[ -n "\${MOCK_GH_CHECKS_JSON_AFTER:-}" && \$c -ge \$MOCK_GH_CHECKS_JSON_AFTER ]]; then out="\${MOCK_GH_CHECKS_JSON_LATER:-}"; fi
      if [[ -z "\$out" ]]; then
        # Real gh: no check on the head yet is an error, even with --json.
        echo "no checks reported on the '\${MOCK_GH_PR_HEADREFNAME:-feature}' branch" >&2
        exit 1
      fi
      printf '%b\n' "\$out"
      exit 0
      ;;
    *" --watch "*)
      : >"${MOCK_BIN_DIR}/checks_watched"
      [[ -n "\${MOCK_GH_CHECKS_WATCH_SLEEP:-}" ]] && sleep "\$MOCK_GH_CHECKS_WATCH_SLEEP"
      exit \${MOCK_GH_CHECKS_WATCH_EXIT:-0}
      ;;
  esac
  if [[ -f "${MOCK_BIN_DIR}/checks_watched" && -n "\${MOCK_GH_CHECKS_AFTER_WATCH_EXIT:-}" ]]; then
    exit \$MOCK_GH_CHECKS_AFTER_WATCH_EXIT
  fi
  [[ -n "\${MOCK_GH_CHECKS_OUTPUT:-}" ]] && echo "\$MOCK_GH_CHECKS_OUTPUT"
  exit \${MOCK_GH_CHECKS_EXIT:-0}
fi
if [[ "\$1" == "pr" && "\$2" == "merge" ]]; then
  : >"${MOCK_BIN_DIR}/merged.\$3"
  exit \${MOCK_GH_MERGE_EXIT:-0}
fi
if [[ "\$1" == "pr" && "\$2" == "list" && " \$* " == *" --head "* && " \$* " == *" --state all "* ]]; then
  repo=""; jq_expr=""
  while [[ \$# -gt 0 ]]; do
    [[ "\$1" == "--repo" ]] && repo="\$2"
    [[ "\$1" == "--jq" ]] && jq_expr="\$2"
    shift
  done
  if [[ -n "\${MOCK_GH_PR_LIST_HEAD_JSON:-}" ]]; then
    printf '%s' "\$MOCK_GH_PR_LIST_HEAD_JSON" | jq -r "\$jq_expr"
    exit \$?
  fi
  v_repo="MOCK_GH_PR_LIST_HEAD_\${repo//[^A-Za-z0-9]/_}"
  out="\${!v_repo:-\${MOCK_GH_PR_LIST_HEAD:-}}"
  [[ -n "\$out" ]] && printf '%b\n' "\$out"
  v_exit="MOCK_GH_PR_LIST_HEAD_EXIT_\${repo//[^A-Za-z0-9]/_}"
  exit \${!v_exit:-\${MOCK_GH_PR_LIST_HEAD_EXIT:-0}}
fi
if [[ "\$1" == "pr" && "\$2" == "list" ]]; then
  [[ -n "\${MOCK_GH_PR_LIST_STACKED:-}" ]] && printf '%b\n' "\$MOCK_GH_PR_LIST_STACKED"
  exit \${MOCK_GH_PR_LIST_EXIT:-0}
fi
exit 0
EOF
  chmod +x "${MOCK_BIN_DIR}/gh"
}

# install_mock_gh_no_auth
# gh is present but `gh auth status` fails.
install_mock_gh_no_auth() {
  MOCK_GH_AUTH_EXIT=1 install_mock_gh
}

# ── Markdownlint mock ──────────────────────────────────────────────────────────

# install_mock_markdownlint
# Creates a fake markdownlint-cli2 at $MOCK_BIN_DIR.
# Exits with $MOCK_MDLINT_EXIT (default 0). Logs full argv to mdlint.log, plus
# a dedicated "FIX_FLAG_SEEN" marker line when --fix is among the args -- lets
# tests assert the fix path was actually invoked (vs. the check path) without
# parsing the raw argv line.
install_mock_markdownlint() {
  local exit_code="${MOCK_MDLINT_EXIT:-0}"
  local cmd_name="${1:-markdownlint-cli2}"
  cat > "${MOCK_BIN_DIR}/${cmd_name}" << EOF
#!/usr/bin/env bash
echo "mock ${cmd_name} \$*" >> "${MOCK_BIN_DIR}/mdlint.log"
for a in "\$@"; do
  [[ "\$a" == "--fix" ]] && echo "FIX_FLAG_SEEN" >> "${MOCK_BIN_DIR}/mdlint.log"
done
if [[ ${exit_code} -ne 0 ]]; then
  echo "mock.md:1 MD001/heading-increment mock error"
fi
exit ${exit_code}
EOF
  chmod +x "${MOCK_BIN_DIR}/${cmd_name}"
}

# install_mock_markdownlint_crash
# Simulates a tool runtime/engine crash (SyntaxError, exit 1, no file:line diagnostics).
install_mock_markdownlint_crash() {
  local cmd_name="${1:-markdownlint-cli2}"
  cat > "${MOCK_BIN_DIR}/${cmd_name}" << EOF
#!/usr/bin/env bash
echo "SyntaxError: Invalid regular expression flags" >&2
exit 1
EOF
  chmod +x "${MOCK_BIN_DIR}/${cmd_name}"
}

# install_mock_markdownlint_fixable
# A markdownlint-cli2-compatible mock for --fix / re-stage flows. Like
# install_mock_ruff_reformatter, `--fix` REWRITES files on disk: a file is
# "unfixable-clean" iff it contains a line exactly equal to the marker
# "MDLINT-BAD"; --fix deletes that line. Without --fix (check mode), it reads
# disk and fails (exit 1) iff any given file still holds the marker. Flag/
# exclusion tokens (-*, !*, glob patterns) are ignored -- only concrete file
# arguments are inspected/rewritten. Portable: no `sed -i`, writes a temp file
# then `mv -f`. Logs argv to $MOCK_BIN_DIR/mdlint.log.
install_mock_markdownlint_fixable() {
  local cmd_name="${1:-markdownlint-cli2}"
  cat > "${MOCK_BIN_DIR}/${cmd_name}" << 'MOCK_EOF'
#!/usr/bin/env bash
echo "mock md $*" >> "${0%/*}/mdlint.log"

is_fix=0
files=()
for a in "$@"; do
  case "$a" in
    --fix) is_fix=1 ;;
    -* | !* | *'*'*) : ;; # flags, exclusions, glob patterns -- not files
    *) files+=("$a") ;;
  esac
done

marker='MDLINT-BAD'

if [[ $is_fix -eq 1 ]]; then
  for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue
    tmp="${f}.cgwmock.$$"
    grep -v -x "$marker" "$f" > "$tmp"
    mv -f "$tmp" "$f"
  done
  exit 0
fi

rc=0
for f in "${files[@]}"; do
  [[ -f "$f" ]] || continue
  if grep -q -x "$marker" "$f"; then
    echo "${f}:1 MD001/heading-increment mock error"
    rc=1
  fi
done
exit $rc
MOCK_EOF
  chmod +x "${MOCK_BIN_DIR}/${cmd_name}"
}

# install_mock_npx
# Creates a fake `npx` that, when invoked as `npx --yes <tool> ...`, delegates
# to whatever mock is already installed in $MOCK_BIN_DIR under <tool>'s name
# (install_mock_markdownlint / install_mock_markdownlint_fixable must be
# installed first, under the name the npx fallback resolves to --
# "markdownlint-cli2"). Exercises the _cgw_detect_markdownlint() npx fallback
# end-to-end without a real npm/node install. Logs argv to
# $MOCK_BIN_DIR/npx.log.
install_mock_npx() {
  cat > "${MOCK_BIN_DIR}/npx" << 'MOCK_EOF'
#!/usr/bin/env bash
echo "mock npx $*" >> "${0%/*}/npx.log"
[[ "$1" == "--yes" ]] && shift
tool="$1"; shift
exec "${0%/*}/${tool}" "$@"
MOCK_EOF
  chmod +x "${MOCK_BIN_DIR}/npx"
}

# install_mock_lint_content_aware
# Creates a ruff mock whose exit status depends on the FILES it receives: for
# each real-file argument, if the file contains the marker "LINT-BAD" it fails
# (exit 1), otherwise it passes. Flags/subcommands are ignored. Lets tests
# assert the commit gate scans only the staged files (G1 scoping).
install_mock_lint_content_aware() {
  cat > "${MOCK_BIN_DIR}/ruff" << 'EOF'
#!/usr/bin/env bash
echo "mock ruff $*" >> "${0%/*}/ruff.log"
rc=0
for a in "$@"; do
  [[ "$a" == -* ]] && continue
  [[ -f "$a" ]] || continue
  grep -q "LINT-BAD" "$a" && rc=1
done
exit $rc
EOF
  chmod +x "${MOCK_BIN_DIR}/ruff"
}

# install_mock_typecheck_content_aware [cmd_name]
# Creates a typechecker mock (default name: mock-typecheck) that scans every
# *.py under its cwd: if any contains the marker "TYPE_ERR" it prints one
# mypy-shaped diagnostic per offending file and exits 1, otherwise exits 0.
# Records its cwd and argv in $MOCK_BIN_DIR/typecheck.log. Lets tests assert
# WHICH tree (working tree vs committed snapshot) a typecheck actually saw.
install_mock_typecheck_content_aware() {
  local cmd_name="${1:-mock-typecheck}"
  cat > "${MOCK_BIN_DIR}/${cmd_name}" << 'EOF'
#!/usr/bin/env bash
echo "mock cwd=$PWD args=$*" >> "${0%/*}/typecheck.log"
rc=0
while IFS= read -r f; do
  if grep -q "TYPE_ERR" "$f"; then
    echo "${f#./}:1: error: mock type error  [misc]"
    rc=1
  fi
done < <(find . -name '*.py' -not -path './.git/*' -not -path './.venv/*')
exit $rc
EOF
  chmod +x "${MOCK_BIN_DIR}/${cmd_name}"
}

# install_mock_markdownlint_content_aware
# Creates a markdownlint mock whose exit status depends on the FILES it receives:
# for each real-file argument, if the file contains the marker "MDLINT-BAD" it
# fails (exit 1), otherwise it passes. Flag/exclusion tokens (-x, !foo) and glob
# patterns (**/*.md) are ignored. Lets tests assert that only the intended files
# are actually scanned (the A1 scoping fix).
install_mock_markdownlint_content_aware() {
  local cmd_name="${1:-markdownlint-cli2}"
  cat > "${MOCK_BIN_DIR}/${cmd_name}" << 'EOF'
#!/usr/bin/env bash
echo "mock md $*" >> "${0%/*}/mdlint.log"
rc=0
for a in "$@"; do
  # Skip flags, exclusions, and glob patterns — inspect only concrete files.
  [[ "$a" == -* || "$a" == !* || "$a" == *'*'* ]] && continue
  [[ -f "$a" ]] || continue
  if grep -q "MDLINT-BAD" "$a"; then
    echo "${a}:1 MD001/heading-increment mock error"
    rc=1
  fi
done
exit $rc
EOF
  chmod +x "${MOCK_BIN_DIR}/${cmd_name}"
}

# install_mock_lint_fixable
# Creates a ruff mock that exits 1 on the first call, then exits 0.
# Use to test the NI auto-fix path where the fix succeeds.
install_mock_lint_fixable() {
  cat > "${MOCK_BIN_DIR}/ruff" << 'MOCK_EOF'
#!/usr/bin/env bash
calls_file="${0%/*}/ruff.calls"
n=$(cat "$calls_file" 2>/dev/null || echo 0)
n=$((n + 1))
echo "$n" > "$calls_file"
echo "mock ruff $*" >> "${0%/*}/ruff.log"
[[ $n -eq 1 ]] && { echo "src/foo.py:10:5: E501 line too long"; exit 1; }
exit 0
MOCK_EOF
  chmod +x "${MOCK_BIN_DIR}/ruff"
}

# install_mock_format_with_errors
# Creates a ruff mock that always outputs "would reformat" and exits 1.
# Use to exercise the FORMAT ERRORS branch in commit_enhanced.sh.
install_mock_format_with_errors() {
  cat > "${MOCK_BIN_DIR}/ruff" << 'MOCK_EOF'
#!/usr/bin/env bash
echo "mock ruff $*" >> "${0%/*}/ruff.log"
echo "1 file would reformat"
exit 1
MOCK_EOF
  chmod +x "${MOCK_BIN_DIR}/ruff"
}

# install_mock_ruff_reformatter
# A ruff-compatible mock for staged-blob vs working-tree divergence tests.
# Unlike every other mock above, `format <files>` (the FIX) REWRITES files on
# disk, simulating a real formatter. A file is "unformatted" iff it contains a
# line exactly equal to the marker "#UNFORMATTED#"; formatting deletes that
# line. `format --check <files>` fails (exit 1) iff any given file still holds
# the marker -- it reads disk, matching the real ruff CLI. `check [--fix]
# <files>` (the lint path) is an intentional no-op so tests can isolate the
# format divergence behavior; exit 0 always. Portable: no `sed -i`, writes a
# temp file then `mv -f`. Logs argv to $MOCK_BIN_DIR/ruff.log.
install_mock_ruff_reformatter() {
  cat > "${MOCK_BIN_DIR}/ruff" << 'MOCK_EOF'
#!/usr/bin/env bash
echo "mock ruff $*" >> "${0%/*}/ruff.log"

subcmd=""
is_check=0
files=()
for a in "$@"; do
  case "$a" in
    --check) is_check=1 ;;
    --fix) : ;; # lint-fix flag; mock lint fix is a no-op
    check | format)
      if [[ -z "$subcmd" ]]; then subcmd="$a"; else files+=("$a"); fi
      ;;
    -*) : ;; # ignore any other flags/excludes
    *) files+=("$a") ;; # a path
  esac
done

marker='#UNFORMATTED#'

# FORMAT FIX: rewrite each file to its formatted form (strip the marker line).
if [[ "$subcmd" == "format" && $is_check -eq 0 ]]; then
  for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue
    tmp="${f}.cgwmock.$$"
    grep -v -x "$marker" "$f" > "$tmp"
    mv -f "$tmp" "$f"
  done
  exit 0
fi

# FORMAT CHECK: fail iff any file still contains the marker (reads DISK).
if [[ "$subcmd" == "format" && $is_check -eq 1 ]]; then
  rc=0
  for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue
    if grep -q -x "$marker" "$f"; then
      echo "would reformat: $f"
      rc=1
    fi
  done
  exit $rc
fi

# LINT check / lint --fix: intentionally inert for these tests.
exit 0
MOCK_EOF
  chmod +x "${MOCK_BIN_DIR}/ruff"
}

# install_mock_ruff_lint_reformatter
# The LINT-path mirror of install_mock_ruff_reformatter: drives `check` /
# `check --fix` (CGW_LINT_CHECK_ARGS / CGW_LINT_FIX_ARGS defaults) instead of
# `format` / `format --check`. A file is "lint-dirty" iff it contains a line
# exactly equal to the marker "#LINTDIRTY#"; `check --fix` REWRITES disk to
# strip that line, matching a real auto-fixing linter. `check` (no --fix)
# fails (exit 1) iff any given file still holds the marker -- it reads disk.
# `format [--check]` is an intentional no-op so tests can isolate the LINT
# auto-fix / re-stage path without a format pass also firing. Portable: no
# `sed -i`, writes a temp file then `mv -f`. Logs argv to
# $MOCK_BIN_DIR/ruff.log.
install_mock_ruff_lint_reformatter() {
  cat > "${MOCK_BIN_DIR}/ruff" << 'MOCK_EOF'
#!/usr/bin/env bash
echo "mock ruff $*" >> "${0%/*}/ruff.log"

subcmd=""
is_fix=0
files=()
for a in "$@"; do
  case "$a" in
    --fix) is_fix=1 ;;
    --check) : ;; # format-check flag; mock format is a no-op here
    check | format)
      if [[ -z "$subcmd" ]]; then subcmd="$a"; else files+=("$a"); fi
      ;;
    -*) : ;; # ignore any other flags/excludes
    *) files+=("$a") ;; # a path
  esac
done

marker='#LINTDIRTY#'

# LINT FIX: rewrite each file to its fixed form (strip the marker line).
if [[ "$subcmd" == "check" && $is_fix -eq 1 ]]; then
  for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue
    tmp="${f}.cgwmock.$$"
    grep -v -x "$marker" "$f" > "$tmp"
    mv -f "$tmp" "$f"
  done
  exit 0
fi

# LINT CHECK: fail iff any file still contains the marker (reads DISK).
if [[ "$subcmd" == "check" && $is_fix -eq 0 ]]; then
  rc=0
  for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue
    if grep -q -x "$marker" "$f"; then
      echo "$f: LINTDIRTY"
      rc=1
    fi
  done
  exit $rc
fi

# FORMAT check / format fix: intentionally inert for these tests.
exit 0
MOCK_EOF
  chmod +x "${MOCK_BIN_DIR}/ruff"
}

# ── gh CLI absence helper ──────────────────────────────────────────────────────

# hide_gh
# Installs a shim in MOCK_BIN_DIR that exits 1 on any invocation, simulating
# an unusable gh CLI. setup_mock_bin must be called first.
# NOTE: `command -v gh` will still find this shim (it's executable), so tests
# exercise the auth-failure path rather than the command-not-found path. On CI,
# gh lives in /usr/bin alongside rm/bash/etc — we cannot safely remove that
# directory from PATH.
hide_gh() {
  cat > "${MOCK_BIN_DIR}/gh" << 'EOF'
#!/usr/bin/env bash
echo "gh: command not found" >&2
exit 1
EOF
  chmod +x "${MOCK_BIN_DIR}/gh"
}
