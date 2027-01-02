#!/usr/bin/env bash
# tests/helpers/setup.bash - Shared test repo setup/teardown helpers
# Usage: load '../helpers/setup'  (from within a .bats file)

# Absolute path to the real project scripts (tests run real scripts against fake repos)
export CGW_PROJECT_ROOT
CGW_PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# Hermetic config: drop every config variable inherited from the caller's shell
# (CGW_SOURCE_BRANCH, CGW_NON_INTERACTIVE, legacy CLAUDE_GIT_*, ...) so a test passes
# or fails the same on a developer machine and on CI. Tests set what they need
# explicitly. Runner knobs (CGW_TEST_*, CGW_RUN_SLOW) and CGW_PROJECT_ROOT survive.
while IFS= read -r _cgw_var; do
  case "${_cgw_var}" in
    CGW_PROJECT_ROOT | CGW_TEST_* | CGW_RUN_SLOW) ;;
    *) unset "${_cgw_var}" ;;
  esac
done < <(compgen -v | grep -E '^(CGW_|CLAUDE_GIT_)')
unset _cgw_var

# Hermetic home: configure.sh probes ~/.claude for the git-guardrail mod (and retires
# the legacy Claude Code hook when it is wired up), so a developer machine that has the
# mod deployed must look the same as CI. Tests that need a populated home set HOME
# themselves.
unset CLAUDE_CODE_PLUGIN_DIRS
HOME="${BATS_RUN_TMPDIR:-${TMPDIR:-/tmp}}/cgw-test-home"
mkdir -p "${HOME}"
export HOME

# Hermetic Git environment isolation: drop host user and system git configs,
# prevent git discovery from escaping above the test sandbox, disable optional index locks,
# and enforce non-interactive prompts and deterministic test author/committer identity.
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CEILING_DIRECTORIES="${BATS_RUN_TMPDIR:-${TEST_TMPDIR:-/tmp}}"
export GIT_OPTIONAL_LOCKS=0
export GIT_TERMINAL_PROMPT=0
export GIT_PAGER=cat
export GIT_AUTHOR_NAME="Test User"
export GIT_AUTHOR_EMAIL="test@example.com"
export GIT_COMMITTER_NAME="Test User"
export GIT_COMMITTER_EMAIL="test@example.com"

# ── Temp directory management ─────────────────────────────────────────────────

# create_temp_dir — set BATS_TEST_TMPDIR to an isolated temp dir
create_temp_dir() {
  # GNU mktemp needs no template; BSD mktemp requires -t. Try GNU first.
  TEST_TMPDIR="$(mktemp -d 2>/dev/null || mktemp -d -t 'cgw.XXXXXX')"
  export TEST_TMPDIR
}

cleanup_temp_dir() {
  # `[[ ]] && rm` would return 1 when a setup() skip fires before TEST_TMPDIR exists, failing teardown.
  if [[ -n "${TEST_TMPDIR:-}" ]]; then
    rm -rf "${TEST_TMPDIR}"
  fi
}

# ── Bare remote repo helper ───────────────────────────────────────────────────

# create_bare_remote <dir>
# Creates a bare git repo at <dir>, used as the `origin` remote.
create_bare_remote() {
  local remote_dir="$1"
  git init --bare "${remote_dir}" --quiet
}

# ── Full test repo ─────────────────────────────────────────────────────────────

# create_test_repo
# Creates a git repo at $TEST_TMPDIR/repo with:
#   - Configured user identity
#   - Initial commit on `main`
#   - `development` branch with one extra commit
#   - Sets TEST_REPO_DIR
create_test_repo() {
  create_temp_dir

  TEST_REPO_DIR="${TEST_TMPDIR}/repo"
  export TEST_REPO_DIR
  mkdir -p "${TEST_REPO_DIR}/scripts/git"

  git -C "${TEST_REPO_DIR}" init --quiet
  git -C "${TEST_REPO_DIR}" config user.email "test@example.com"
  git -C "${TEST_REPO_DIR}" config user.name "Test User"
  git -C "${TEST_REPO_DIR}" config core.autocrlf false

  # Initial commit on main
  echo "# Test Repo" > "${TEST_REPO_DIR}/README.md"
  git -C "${TEST_REPO_DIR}" add README.md
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: initial commit"
  git -C "${TEST_REPO_DIR}" checkout --quiet -b main 2>/dev/null || \
    git -C "${TEST_REPO_DIR}" branch -m main 2>/dev/null || true

  # development branch with extra commit
  git -C "${TEST_REPO_DIR}" checkout --quiet -b development
  echo "# Dev note" > "${TEST_REPO_DIR}/DEV.md"
  git -C "${TEST_REPO_DIR}" add DEV.md
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev commit"

  git -C "${TEST_REPO_DIR}" checkout --quiet main
}

# create_test_repo_with_remote
# Same as create_test_repo but adds a local bare repo as `origin`
# and pushes both branches, so remote tracking refs exist.
create_test_repo_with_remote() {
  create_test_repo

  TEST_REMOTE_DIR="${TEST_TMPDIR}/remote.git"
  export TEST_REMOTE_DIR
  create_bare_remote "${TEST_REMOTE_DIR}"

  git -C "${TEST_REPO_DIR}" remote add origin "${TEST_REMOTE_DIR}"
  git -C "${TEST_REPO_DIR}" push --quiet --all origin
  git -C "${TEST_REPO_DIR}" push --quiet --set-upstream origin main
  git -C "${TEST_REPO_DIR}" push --quiet --set-upstream origin development
}

# cleanup_test_repo — remove all temp dirs
cleanup_test_repo() {
  cleanup_temp_dir
}

# create_test_worktree [<branch>]
# Requires create_test_repo (or create_test_repo_with_remote) to have already
# run. Reproduces a real gitignored-tooling install (F5): commits a .gitignore
# for scripts/git/ and .githooks/ on `development`, then drops REAL, UNTRACKED
# copies of both into the main worktree (TEST_REPO_DIR) -- exactly what a
# `configure.sh` install that gitignores them looks like on disk. Because
# neither is ever `git add`ed, `git worktree add` (which only checks out
# TRACKED content) naturally does NOT create them in the new worktree,
# reproducing the original bug scenario without any extra fakery.
# Sets TEST_WORKTREE_DIR to the new linked worktree's absolute path.
create_test_worktree() {
  local branch="${1:-worktree-topic}"

  git -C "${TEST_REPO_DIR}" checkout --quiet development
  cat > "${TEST_REPO_DIR}/.gitignore" <<'EOF'
scripts/git/
.githooks/
logs/
EOF
  git -C "${TEST_REPO_DIR}" add .gitignore
  git -C "${TEST_REPO_DIR}" commit --quiet --no-verify -m "chore: gitignore CGW tooling"
  git -C "${TEST_REPO_DIR}" checkout --quiet main

  mkdir -p "${TEST_REPO_DIR}/scripts/git"
  cp -r "${CGW_PROJECT_ROOT}/scripts/git/." "${TEST_REPO_DIR}/scripts/git/"
  mkdir -p "${TEST_REPO_DIR}/.githooks"
  cp "${CGW_PROJECT_ROOT}/hooks/"* "${TEST_REPO_DIR}/.githooks/"
  chmod +x "${TEST_REPO_DIR}/.githooks/"*

  TEST_WORKTREE_DIR="${TEST_TMPDIR}/wt"
  export TEST_WORKTREE_DIR
  git -C "${TEST_REPO_DIR}" worktree add --quiet -b "${branch}" "${TEST_WORKTREE_DIR}" development
}

# ── File-scoped repo helpers (setup_file / teardown_file) ────────────────────
# Use these when every test in a .bats file needs the same starting repo state
# and no test mutates the repo destructively (branch renames, reset --hard).
# Bats auto-cleans BATS_FILE_TMPDIR after teardown_file — no manual cleanup needed.

# setup_file_create_test_repo
#   Like create_test_repo but backed by BATS_FILE_TMPDIR (one repo per file).
#   Does NOT set TEST_TMPDIR so that cleanup_temp_dir doesn't remove the shared dir.
setup_file_create_test_repo() {
  TEST_REPO_DIR="${BATS_FILE_TMPDIR}/repo"
  export TEST_REPO_DIR
  mkdir -p "${TEST_REPO_DIR}/scripts/git"

  git -C "${TEST_REPO_DIR}" init --quiet
  git -C "${TEST_REPO_DIR}" config user.email "test@example.com"
  git -C "${TEST_REPO_DIR}" config user.name "Test User"
  git -C "${TEST_REPO_DIR}" config core.autocrlf false

  echo "# Test Repo" > "${TEST_REPO_DIR}/README.md"
  git -C "${TEST_REPO_DIR}" add README.md
  git -C "${TEST_REPO_DIR}" commit --quiet -m "chore: initial commit"
  git -C "${TEST_REPO_DIR}" checkout --quiet -b main 2>/dev/null || \
    git -C "${TEST_REPO_DIR}" branch -m main 2>/dev/null || true

  git -C "${TEST_REPO_DIR}" checkout --quiet -b development
  echo "# Dev note" > "${TEST_REPO_DIR}/DEV.md"
  git -C "${TEST_REPO_DIR}" add DEV.md
  git -C "${TEST_REPO_DIR}" commit --quiet -m "feat: dev commit"

  git -C "${TEST_REPO_DIR}" checkout --quiet main
}

# setup_file_create_test_repo_with_remote
#   Like create_test_repo_with_remote but backed by BATS_FILE_TMPDIR.
setup_file_create_test_repo_with_remote() {
  setup_file_create_test_repo

  TEST_REMOTE_DIR="${BATS_FILE_TMPDIR}/remote.git"
  export TEST_REMOTE_DIR
  create_bare_remote "${TEST_REMOTE_DIR}"

  git -C "${TEST_REPO_DIR}" remote add origin "${TEST_REMOTE_DIR}"
  git -C "${TEST_REPO_DIR}" push --quiet --all origin
  git -C "${TEST_REPO_DIR}" push --quiet --set-upstream origin main
  git -C "${TEST_REPO_DIR}" push --quiet --set-upstream origin development
}

# ── Environment requirement guards ───────────────────────────────────────────
# Call at the top of a @test body; issues bats `skip` when a prerequisite is absent.

# _require_jq — skip when jq is not on PATH.
# Use for tests that exercise jq-dependent behaviour (guardrail parsing,
# configure.sh settings-merge). Without jq the code under test fails open
# by design, so the test cannot assert the blocking/merge outcome.
_require_jq() { command -v jq >/dev/null 2>&1 || skip "requires jq"; }

# _require_no_typechecker — skip when any Python typechecker is on PATH.
# Use for tests whose precondition is "no typechecker detected". configure.sh
# probes command -v pyrefly/pyright/mypy; if one is present it detects it
# correctly and suppresses the "pip install pyrefly" hint, defeating the test.
_require_no_typechecker() {
  local tc
  for tc in pyrefly pyright mypy; do
    if command -v "${tc}" >/dev/null 2>&1; then
      skip "typechecker '${tc}' on PATH — cannot simulate 'none'"
    fi
  done
}

# ── Script path helpers ────────────────────────────────────────────────────────

# script_path <name>  — returns absolute path to scripts/git/<name>
script_path() {
  echo "${CGW_PROJECT_ROOT}/scripts/git/$1"
}

# run_script <name> [args...]
# Runs a CGW script with SCRIPT_DIR pointing at the real scripts/git/ directory.
# The current directory is TEST_REPO_DIR (if set), or the temp dir.
run_script() {
  local script_name="$1"
  shift
  local script_file
  script_file="$(script_path "${script_name}")"

  local work_dir="${TEST_REPO_DIR:-${TEST_TMPDIR:-$(pwd)}}"

  (
    cd "${work_dir}" || exit 1
    export SCRIPT_DIR="${CGW_PROJECT_ROOT}/scripts/git"
    export PROJECT_ROOT="${work_dir}"
    # SOURCE has no built-in default (it's an explicit per-invocation choice -- see
    # _config.sh); create_test_repo/create_test_repo_with_remote always produce a real
    # 'development' branch, so default to it here the same way a real configure.sh run
    # would (only when the caller hasn't already set/exported a different value or
    # passed --source), keeping tests that never touch branches unaffected.
    export CGW_SOURCE_BRANCH="${CGW_SOURCE_BRANCH:-development}"
    bash "${script_file}" "$@"
  )
}

# run_script_at <dir> <name> [args...]
# Like run_script, but runs from an explicit <dir> instead of TEST_REPO_DIR,
# and deliberately does NOT pin PROJECT_ROOT/SCRIPT_DIR env vars. Worktree
# tests need the script's OWN auto-detection (git rev-parse --show-toplevel,
# main-worktree fallback, etc.) to run for real against <dir> -- pinning
# PROJECT_ROOT the way run_script does would bypass exactly the logic being
# tested.
run_script_at() {
  local work_dir="$1" script_name="$2"
  shift 2
  local script_file
  script_file="$(script_path "${script_name}")"

  (
    cd "${work_dir}" || exit 1
    export CGW_SOURCE_BRANCH="${CGW_SOURCE_BRANCH:-development}"
    bash "${script_file}" "$@"
  )
}

# extract_shell_function <file> <name>
# Prints the source of a top-level shell function so a test can define it in
# a fresh bash without executing the file's main. Ends at the first "}" at
# column 0 that is not inside a <<'PYEOF' heredoc (configure.sh embeds Python).
extract_shell_function() {
  awk -v fn="$2" '
    $0 == fn "() {" { inside = 1 }
    inside && /<<'"'"'PYEOF'"'"'/ { heredoc = 1 }
    inside && heredoc && $0 == "PYEOF" { heredoc = 0; print; next }
    inside { print }
    inside && !heredoc && $0 == "}" { exit }
  ' "$1"
}

# install_wrappers <checkout> — put the real scripts/git there, git-ignored as configure.sh does, so
# that a command which a script prints for the user can run as printed.
install_wrappers() {
  local exclude
  exclude="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir)/info/exclude"
  grep -qxF scripts/git/ "${exclude}" 2>/dev/null || printf '%s\n' .cgw.conf logs/ scripts/git/ >>"${exclude}"
  mkdir -p "$1/scripts"
  cp -R "${CGW_PROJECT_ROOT}/scripts/git" "$1/scripts/"
  chmod +x "$1"/scripts/git/*.sh # as on Windows, where each file with a shebang is executable
}

# run_printed <dir> <command> [args] — run a printed command from <dir>, as a user would paste it, with
# more args for the script, and with none of the variables that pin a script to the test repo
run_printed() {
  local cmd="$2"
  [[ "${cmd}" == "("*")" ]] && cmd="${cmd%)} ${3:-})" || cmd+=" ${3:-}"
  run env -u SCRIPT_DIR -u PROJECT_ROOT CGW_NON_INTERACTIVE=1 bash -c "cd '$1' && ${cmd}"
}

# guardrail_installer_functions — the configure.sh agent-harness installer
# functions, extracted for use inside a test's `bash -c` (sourcing configure.sh
# would run its main). Covers the guardrail registrar (spec / query /
# modifier), both guardrail installers, and the harness spec, skill installer
# and prompt step.
guardrail_installer_functions() {
  local cfg="${CGW_PROJECT_ROOT}/scripts/git/configure.sh" fn
  for fn in _resolve_template_dir _json_escape_string _guardrail_spec _guardrail_is_registered \
    _agy_registered_cmd_resolves _register_guardrail _install_guardrail_core \
    _install_cc_guardrail _install_agy_guardrail \
    _harness_spec _install_harness_skill _offer_harness_install; do
    extract_shell_function "${cfg}" "${fn}"
  done
}

# HIDE_JQ — prelude for a test's `bash -c` that makes `command -v jq` fail, so
# configure.sh takes its no-jq backends (fresh write, python, manual) without
# touching PATH. Every other `command` call passes through unchanged.
# shellcheck disable=SC2016
HIDE_JQ='command() { if [[ "$1" == -v && "$2" == jq ]]; then return 1; fi; builtin command "$@"; }'
