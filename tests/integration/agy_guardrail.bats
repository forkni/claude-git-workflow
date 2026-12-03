#!/usr/bin/env bats
# tests/integration/agy_guardrail.bats — Tests for agy-block-dangerous-git.sh
# and the configure.sh Antigravity integration.
# Runs: bats tests/integration/agy_guardrail.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

GUARDRAIL_SCRIPT="${CGW_PROJECT_ROOT}/hooks/agy-block-dangerous-git.sh"

setup() {
  create_test_repo
  setup_mock_bin
  install_mock_lint
}

teardown() {
  cleanup_test_repo
}

# Helper: pipe a command string into the guardrail as an Antigravity toolCall payload
_run_guardrail() {
  local cmd="$1"
  local json
  printf -v json '{"toolCall":{"name":"run_command","args":{"CommandLine":"%s"}}}' "${cmd}"
  bash "${GUARDRAIL_SCRIPT}" <<< "${json}"
}

_run_configure() {
  bash -c "
    cd '${TEST_REPO_DIR}'
    export SCRIPT_DIR='${CGW_PROJECT_ROOT}/scripts/git'
    export PROJECT_ROOT='${TEST_REPO_DIR}'
    export CGW_NON_INTERACTIVE=1
    bash '${CGW_PROJECT_ROOT}/scripts/git/configure.sh' $*
  "
}

# ── Antigravity guardrail script: blocked commands ────────────────────────────

@test "agy guardrail blocks raw git commit" {
  _require_jq
  run _run_guardrail "git commit -m 'test'"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"deny\" ]]
  [[ "${output}" == *"commit_enhanced.sh"* ]]
}

@test "agy guardrail blocks git commit with no args" {
  _require_jq
  run _run_guardrail "git commit"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"deny\" ]]
}

@test "agy guardrail blocks --no-verify flag" {
  _require_jq
  run _run_guardrail "git push --no-verify origin main"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"deny\" ]]
}

@test "agy guardrail blocks git push --force" {
  _require_jq
  run _run_guardrail "git push --force origin main"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"deny\" ]]
  [[ "${output}" == *"push_validated.sh"* ]]
}

@test "agy guardrail blocks git reset --hard" {
  _require_jq
  run _run_guardrail "git reset --hard HEAD~1"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"deny\" ]]
}

@test "agy guardrail blocks git clean -f" {
  _require_jq
  run _run_guardrail "git clean -fd"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"deny\" ]]
}

@test "agy guardrail blocks git branch -D" {
  _require_jq
  run _run_guardrail "git branch -D old-feature"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"deny\" ]]
}

@test "agy guardrail blocks rm -rf .git" {
  _require_jq
  run _run_guardrail "rm -rf .git"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"deny\" ]]
}

# ── Antigravity guardrail script: allowed commands ────────────────────────────

@test "agy guardrail allows commit_enhanced.sh" {
  _require_jq
  run _run_guardrail "./scripts/git/commit_enhanced.sh 'feat: test'"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"allow\" ]]
}

@test "agy guardrail allows push_validated.sh" {
  _require_jq
  run _run_guardrail "./scripts/git/push_validated.sh"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"allow\" ]]
}

@test "agy guardrail allows git status" {
  _require_jq
  run _run_guardrail "git status"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"allow\" ]]
}

@test "agy guardrail allows git push --force-with-lease" {
  _require_jq
  run _run_guardrail "git push --force-with-lease origin feature"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"allow\" ]]
}

# ── SKIP_CGW_GUARDRAIL env var ────────────────────────────────────────────────

@test "SKIP_CGW_GUARDRAIL=1 bypasses guardrail" {
  _require_jq
  local json
  printf -v json '{"toolCall":{"name":"run_command","args":{"CommandLine":"git commit -m \"raw commit\""}}}'
  run env SKIP_CGW_GUARDRAIL=1 bash "${GUARDRAIL_SCRIPT}" <<< "${json}"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"allow\" ]]
}

# ── configure.sh Antigravity installation ─────────────────────────────────────

@test "configure.sh installs Antigravity skill and hooks.json when .agents exists" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.agents"
  run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/.agents/skills/auto-git-workflow/SKILL.md" ]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  [ -f "${TEST_REPO_DIR}/.agents/hooks.json" ]
  grep -q "cgw-git-guardrail" "${TEST_REPO_DIR}/.agents/hooks.json"
}

@test "configure.sh --skip-agy-skill skips Antigravity skill but installs guardrail" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.agents"
  run _run_configure "--non-interactive --skip-agy-skill"
  [ "${status}" -eq 0 ]
  [ ! -f "${TEST_REPO_DIR}/.agents/skills/auto-git-workflow/SKILL.md" ]
  [ -f "${TEST_REPO_DIR}/.agents/hooks.json" ]
}

@test "configure.sh --skip-agy-guardrail skips Antigravity guardrail" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.agents"
  run _run_configure "--non-interactive --skip-agy-guardrail"
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/.agents/skills/auto-git-workflow/SKILL.md" ]
  [ ! -f "${TEST_REPO_DIR}/.agents/hooks.json" ]
}

@test "no-jq hooks.json writer emits valid JSON for a command with embedded quotes" {
  _require_jq
  # Regression: the from-scratch printf path interpolated hook_cmd raw, so the
  # local guardrail command (bash -c "if ...") produced malformed JSON that
  # Antigravity could not load, while configure.sh still reported success.
  local hooks_json="${TEST_REPO_DIR}/hooks.json"
  local cmd='bash -c "if [ -f a.sh ]; then exec bash a.sh; else exec bash '"'"'/p/b.sh'"'"'; fi"'
  bash -c "
    ${HIDE_JQ}
    $(guardrail_installer_functions)
    if _guardrail_is_registered agy \"\$1\"; then echo 'already registered'; else _register_guardrail agy \"\$1\" \"\$2\"; fi
  " _ "${hooks_json}" "${cmd}"
  jq -e . "${hooks_json}" >/dev/null
  local registered
  registered="$(jq -r '."cgw-git-guardrail".PreToolUse[0].hooks[0].command' "${hooks_json}")"
  [ "${registered}" == "${cmd}" ]
}

@test "configure.sh reports failure and leaves a malformed hooks.json untouched" {
  _require_jq
  # Regression: the jq merge result was never checked, so a malformed hooks.json
  # left the guardrail unregistered while configure.sh printed [OK].
  mkdir -p "${TEST_REPO_DIR}/.agents"
  printf '{ not json
' >"${TEST_REPO_DIR}/.agents/hooks.json"
  run _run_configure "--non-interactive"
  [[ "${output}" == *"Guardrail NOT registered"* ]]
  [[ "${output}" != *"Antigravity PreToolUse guardrail registered"* ]]
  [ "$(cat "${TEST_REPO_DIR}/.agents/hooks.json")" == "$(printf '{ not json')" ]
}

@test "configure.sh --skip-antigravity skips both skill and guardrail" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.agents"
  run _run_configure "--non-interactive --skip-antigravity"
  [ "${status}" -eq 0 ]
  [ ! -f "${TEST_REPO_DIR}/.agents/skills/auto-git-workflow/SKILL.md" ]
  [ ! -f "${TEST_REPO_DIR}/.agents/hooks.json" ]
}

@test "configure.sh replaces legacy broken bash -c entry in hooks.json" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.agents"
  cat <<'EOF' >"${TEST_REPO_DIR}/.agents/hooks.json"
{
  "cgw-git-guardrail": {
    "PreToolUse": [
      {
        "matcher": "run_command",
        "hooks": [
          {
            "type": "command",
            "command": "bash -c \"if [ -f .agents/hooks/agy-block-dangerous-git.sh ]; then ...; fi\""
          }
        ]
      }
    ]
  }
}
EOF
  run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  local registered_cmd
  registered_cmd="$(jq -r '."cgw-git-guardrail".PreToolUse[0].hooks[0].command' "${TEST_REPO_DIR}/.agents/hooks.json")"
  [[ "${registered_cmd}" != *"bash -c"* ]]
  [[ "${registered_cmd}" =~ agy-block-dangerous-git ]]
}

@test "registered Antigravity hook command executes without syntax errors via cmd.exe on Windows" {
  _require_jq
  case "$(uname -s 2>/dev/null)" in
    MINGW* | MSYS* | CYGWIN*) ;;
    *) skip "Windows cmd.exe test only" ;;
  esac
  mkdir -p "${TEST_REPO_DIR}/.agents"
  run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  local registered_cmd
  registered_cmd="$(jq -r '."cgw-git-guardrail".PreToolUse[0].hooks[0].command' "${TEST_REPO_DIR}/.agents/hooks.json")"
  [ -n "${registered_cmd}" ]
  local payload='{"toolCall":{"name":"run_command","args":{"CommandLine":"git commit -m \"test\""}}}'
  run bash -c "echo '${payload}' | cmd.exe //c \"${registered_cmd}\""
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"deny\" ]]
  [[ "${output}" != *"syntax error"* ]]
}

@test "Antigravity install refuses to fall back to the Claude Code guardrail script" {
  # Regression: when hooks/agy-block-dangerous-git.sh was missing but
  # hooks/cc-block-dangerous-git.sh was present (configure.sh newer than the
  # hooks/ dir next to it), the installer copied the cc script into the agy
  # slot. A cc script predating Antigravity support cannot parse the toolCall
  # payload and silently allows every command -- a fail-open guardrail
  # reported as installed. The install must fail with the re-copy guidance.
  local fake_cgw="${TEST_REPO_DIR}/fake_cgw"
  mkdir -p "${fake_cgw}/scripts/git" "${fake_cgw}/hooks"
  printf '#!/usr/bin/env bash\nexit 0\n' >"${fake_cgw}/hooks/cc-block-dangerous-git.sh"
  run bash -c "
    SCRIPT_DIR='${fake_cgw}/scripts/git'
    PROJECT_ROOT='${TEST_REPO_DIR}'
    HOME='${TEST_REPO_DIR}/home'
    $(guardrail_installer_functions)
    _install_agy_guardrail local
  "
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"agy-block-dangerous-git.sh not found"* ]]
  [ ! -f "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  [ ! -f "${TEST_REPO_DIR}/.agents/hooks.json" ]
}

@test "install copies the shared guardrail core next to the Antigravity adapter and the smoke test denies" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.agents"
  run _run_configure "--non-interactive"
  [ -f "${TEST_REPO_DIR}/.agents/hooks/_guardrail_core.sh" ]
  [[ "${output}" == *"Smoke test passed: registered Antigravity guardrail blocks raw git commit"* ]]
}

@test "Antigravity adapter without its core fails open with a warning and decision allow" {
  _require_jq
  local lone="${TEST_REPO_DIR}/lone"
  mkdir -p "${lone}"
  cp "${GUARDRAIL_SCRIPT}" "${lone}/"
  run bash "${lone}/agy-block-dangerous-git.sh" <<<'{"toolCall":{"args":{"CommandLine":"git commit -m x"}}}'
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"_guardrail_core.sh not found"* ]]
  [[ "${output}" =~ \"decision\":[[:space:]]*\"allow\" ]]
}

@test "no-jq idempotency uses the jq path's per-entry rule, not a file-wide grep" {
  command -v python3 >/dev/null 2>&1 || command -v python >/dev/null 2>&1 || skip "requires python"
  # Regression: without jq, "already registered" meant "the file mentions
  # cgw-git-guardrail and contains no 'bash -c' ANYWHERE", while the jq path
  # checks each registered command. A valid entry next to an unrelated hook
  # that happens to use `bash -c` was re-registered on every run.
  local hooks_json="${TEST_REPO_DIR}/hooks.json"
  cat >"${hooks_json}" <<'JSON_EOF'
{
  "other-tool": {"PreToolUse": [{"matcher": "run_command", "hooks": [{"type": "command", "command": "bash -c \"echo other\""}]}]},
  "cgw-git-guardrail": {"PreToolUse": [{"matcher": "run_command", "hooks": [{"type": "command", "command": "bash /p/.agents/hooks/agy-block-dangerous-git.sh"}]}]}
}
JSON_EOF
  run bash -c "
    ${HIDE_JQ}
    $(guardrail_installer_functions)
    if _guardrail_is_registered agy \"\$1\"; then echo 'already registered'; else _register_guardrail agy \"\$1\" \"\$2\"; fi
  " _ "${hooks_json}" "bash /p/.agents/hooks/agy-block-dangerous-git.sh"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"already registered"* ]]
}

@test "no-jq idempotency still replaces a legacy bash -c guardrail entry" {
  _require_jq
  command -v python3 >/dev/null 2>&1 || command -v python >/dev/null 2>&1 || skip "requires python"
  local hooks_json="${TEST_REPO_DIR}/hooks.json"
  cat >"${hooks_json}" <<'JSON_EOF'
{
  "cgw-git-guardrail": {"PreToolUse": [{"matcher": "run_command", "hooks": [{"type": "command", "command": "bash -c \"if [ -f .agents/hooks/agy-block-dangerous-git.sh ]; then exec bash .agents/hooks/agy-block-dangerous-git.sh; fi\""}]}]}
}
JSON_EOF
  run bash -c "
    ${HIDE_JQ}
    $(guardrail_installer_functions)
    if _guardrail_is_registered agy \"\$1\"; then echo 'already registered'; else _register_guardrail agy \"\$1\" \"\$2\"; fi
  " _ "${hooks_json}" "bash /p/.agents/hooks/agy-block-dangerous-git.sh"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"already registered"* ]]
  [ "$(jq -r '."cgw-git-guardrail".PreToolUse[0].hooks[0].command' "${hooks_json}")" == "bash /p/.agents/hooks/agy-block-dangerous-git.sh" ]
}

# Shared fixture for the merge-strategy tests: a foreign (non-CGW) entry and a
# legacy CGW entry, both under the cgw-git-guardrail key.
_write_mixed_agy_hooks_json() {
  cat >"$1" <<'JSON_EOF'
{
  "cgw-git-guardrail": {"PreToolUse": [
    {"matcher": "run_command", "hooks": [{"type": "command", "command": "bash /opt/other-audit.sh"}]},
    {"matcher": "run_command", "hooks": [{"type": "command", "command": "bash -c \"exec bash .agents/hooks/agy-block-dangerous-git.sh\""}]}
  ]}
}
JSON_EOF
}

@test "Antigravity install replaces stale CGW entries and keeps foreign ones (jq path)" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.agents"
  _write_mixed_agy_hooks_json "${TEST_REPO_DIR}/.agents/hooks.json"
  run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  local f="${TEST_REPO_DIR}/.agents/hooks.json"
  [ "$(jq '."cgw-git-guardrail".PreToolUse | length' "${f}")" -eq 2 ]
  [ "$(jq -r '."cgw-git-guardrail".PreToolUse[0].hooks[0].command' "${f}")" == "bash /opt/other-audit.sh" ]
  [[ "$(jq -r '."cgw-git-guardrail".PreToolUse[1].hooks[0].command' "${f}")" != *"bash -c"* ]]
}

@test "Antigravity install replaces stale CGW entries and keeps foreign ones (python path)" {
  _require_jq
  command -v python3 >/dev/null 2>&1 || command -v python >/dev/null 2>&1 || skip "requires python"
  local f="${TEST_REPO_DIR}/hooks.json"
  _write_mixed_agy_hooks_json "${f}"
  run bash -c "
    ${HIDE_JQ}
    $(guardrail_installer_functions)
    if _guardrail_is_registered agy \"\$1\"; then echo 'already registered'; else _register_guardrail agy \"\$1\" \"\$2\"; fi
  " _ "${f}" "bash /p/.agents/hooks/agy-block-dangerous-git.sh"
  [ "${status}" -eq 0 ]
  [ "$(jq '."cgw-git-guardrail".PreToolUse | length' "${f}")" -eq 2 ]
  [ "$(jq -r '."cgw-git-guardrail".PreToolUse[0].hooks[0].command' "${f}")" == "bash /opt/other-audit.sh" ]
  [ "$(jq -r '."cgw-git-guardrail".PreToolUse[1].hooks[0].command' "${f}")" == "bash /p/.agents/hooks/agy-block-dangerous-git.sh" ]
}

@test "configure.sh replaces a registered Antigravity guardrail command whose script path does not exist on this machine" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.agents"
  cat >"${TEST_REPO_DIR}/.agents/hooks.json" <<'JSON_EOF'
{
  "cgw-git-guardrail": {
    "PreToolUse": [
      {
        "matcher": "run_command",
        "hooks": [
          {
            "type": "command",
            "command": "Z:/nonexistent/workstation/repo/.agents/hooks/agy-block-dangerous-git.cmd"
          }
        ]
      }
    ]
  }
}
JSON_EOF
  run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  local registered_cmd
  registered_cmd="$(jq -r '."cgw-git-guardrail".PreToolUse[0].hooks[0].command' "${TEST_REPO_DIR}/.agents/hooks.json")"
  [[ "${registered_cmd}" != *"Z:/nonexistent"* ]]
  [[ "${registered_cmd}" == *"agy-block-dangerous-git"* ]]
}

@test "configure.sh preserves a drive-agnostic ~/.gemini Antigravity guardrail command when target exists" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.agents" "${HOME}/.gemini/config/hooks"
  cp "${CGW_PROJECT_ROOT}/hooks/agy-block-dangerous-git.cmd" "${HOME}/.gemini/config/hooks/agy-block-dangerous-git.cmd"
  cat >"${TEST_REPO_DIR}/.agents/hooks.json" <<'JSON_EOF'
{
  "cgw-git-guardrail": {
    "PreToolUse": [
      {
        "matcher": "run_command",
        "hooks": [
          {
            "type": "command",
            "command": "~/.gemini/config/hooks/agy-block-dangerous-git.cmd",
            "timeout": 10
          }
        ]
      }
    ]
  }
}
JSON_EOF
  run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"already registered"* ]]
  local registered_cmd
  registered_cmd="$(jq -r '."cgw-git-guardrail".PreToolUse[0].hooks[0].command' "${TEST_REPO_DIR}/.agents/hooks.json")"
  [ "${registered_cmd}" = "~/.gemini/config/hooks/agy-block-dangerous-git.cmd" ]
}

# ── The stdlib-Python guardrail supersedes the legacy Antigravity hook ────────

# Helper: a fake HOME where ~/.claude/tools/git_guardrail.py serves Antigravity
# through the global ~/.gemini/config/hooks.json, as a claude-dotfiles
# install.ps1 deploys it. $1=wired (hooks.json names the script, the default),
# unwired (script only) or noscript (hooks.json only). Echoes the home path.
_pyguard_home() {
  local kind="${1:-wired}"
  local h="${TEST_TMPDIR}/pyguardhome-${kind}"
  mkdir -p "${h}/.claude/tools" "${h}/.gemini/config"
  [[ "${kind}" == "noscript" ]] || echo "# stub" >"${h}/.claude/tools/git_guardrail.py"
  if [[ "${kind}" != "unwired" ]]; then
    printf '{"cgw-git-guardrail":{"PreToolUse":[{"matcher":"run_command","hooks":[{"type":"command","command":"python \\"%s/.claude/tools/git_guardrail.py\\"","timeout":10}]}]}}\n' \
      "${h}" >"${h}/.gemini/config/hooks.json"
  fi
  echo "${h}"
}

@test "python guardrail active: legacy Antigravity guardrail is not installed" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  HOME="$(_pyguard_home wired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/.agents/skills/auto-git-workflow/SKILL.md" ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks.json" ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.cmd" ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks/_guardrail_core.sh" ]
}

@test "python guardrail script without a global registration: legacy guardrail is still installed" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  HOME="$(_pyguard_home unwired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  grep -q "agy-block-dangerous-git" "${TEST_REPO_DIR}/.agents/hooks.json"
}

@test "python guardrail registered but its script is missing: legacy guardrail is still installed" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  HOME="$(_pyguard_home noscript)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  grep -q "agy-block-dangerous-git" "${TEST_REPO_DIR}/.agents/hooks.json"
}

@test "python guardrail registered from outside ~/.claude/tools: legacy guardrail is still installed" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  local h
  h="$(_pyguard_home unwired)"
  printf '{"cgw-git-guardrail":{"PreToolUse":[{"matcher":"run_command","hooks":[{"type":"command","command":"python \\"%s/old-tools/git_guardrail.py\\""}]}]}}\n' \
    "${h}" >"${h}/.gemini/config/hooks.json"
  HOME="${h}" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  grep -q "agy-block-dangerous-git" "${TEST_REPO_DIR}/.agents/hooks.json"
}

@test "python guardrail active: an existing legacy install is retired, foreign hooks kept" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.agents"
  _run_configure "--non-interactive"
  [ -f "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  local j="${TEST_REPO_DIR}/.agents/hooks.json" tmp
  tmp="$(mktemp)"
  jq '."cgw-git-guardrail".PreToolUse += [{"matcher":"run_command","hooks":[{"type":"command","command":"keep-me.sh"}]}]' "${j}" >"${tmp}"
  mv "${tmp}" "${j}"

  local h
  h="$(_pyguard_home wired)"
  HOME="${h}" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.cmd" ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks/_guardrail_core.sh" ]
  run ! grep -q "agy-block-dangerous-git" "${j}"
  grep -q "keep-me.sh" "${j}"
  jq -e . "${j}" >/dev/null
  # The global registration of the Python guardrail is left alone
  grep -q "git_guardrail.py" "${h}/.gemini/config/hooks.json"
}

@test "python guardrail active: a project hooks.json left empty by the retire is removed" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  _run_configure "--non-interactive"
  [ -f "${TEST_REPO_DIR}/.agents/hooks.json" ]
  HOME="$(_pyguard_home wired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks.json" ]
}

@test "python guardrail active: a customised legacy .cmd is kept with a warning" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  _run_configure "--non-interactive"
  echo "rem local tweak" >>"${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.cmd"
  HOME="$(_pyguard_home wired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.cmd" ]
  [[ "${output}" == *"differs from the stock CGW copy"* ]]
  # The stock siblings are still retired
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks/_guardrail_core.sh" ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks.json" ]
}

@test "python guardrail active and nothing installed: a project-owned .cmd shim is left alone, quietly" {
  mkdir -p "${TEST_REPO_DIR}/.agents/hooks"
  echo "@echo off" >"${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.cmd"
  HOME="$(_pyguard_home wired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [ "$(cat "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.cmd")" = "@echo off" ]
  [[ "${output}" != *"retiring the legacy"* ]]
  [[ "${output}" != *"differs from the stock CGW copy"* ]]
}

# ── a tracked install belongs to every clone: never retired (ADR-0009) ───────

_track() {
  git -C "${TEST_REPO_DIR}" add -f -- "$@"
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet -m "chore: track $*"
}

@test "python guardrail active: a tracked install is kept, not retired" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  _run_configure "--non-interactive"
  _track .agents/hooks.json .agents/hooks

  HOME="$(_pyguard_home wired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"retiring the legacy"* ]]
  [[ "${output}" == *"tracked in git"* ]]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/_guardrail_core.sh" ]
  grep -q "agy-block-dangerous-git" "${TEST_REPO_DIR}/.agents/hooks.json"
  # The guardrail files the team shares are unchanged
  [ -z "$(git -C "${TEST_REPO_DIR}" status --porcelain -- .agents/hooks.json .agents/hooks)" ]
}

@test "python guardrail active: a tracked install is still maintained" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  _run_configure "--non-interactive"
  _track .agents/hooks.json .agents/hooks
  rm "${TEST_REPO_DIR}/.agents/hooks/_guardrail_core.sh"

  HOME="$(_pyguard_home wired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/_guardrail_core.sh" ]
}

@test "python guardrail active: one tracked part keeps the whole install" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  _run_configure "--non-interactive"
  _track .agents/hooks.json

  HOME="$(_pyguard_home wired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"retiring the legacy"* ]]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/_guardrail_core.sh" ]
  grep -q "agy-block-dangerous-git" "${TEST_REPO_DIR}/.agents/hooks.json"
}

@test "python guardrail active: a tracked stock .cmd runner keeps the whole install" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  _run_configure "--non-interactive"
  _track .agents/hooks/agy-block-dangerous-git.cmd

  HOME="$(_pyguard_home wired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"tracked in git"* ]]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  grep -q "agy-block-dangerous-git" "${TEST_REPO_DIR}/.agents/hooks.json"
}

# A project that tracks its own .cmd shim at the runner's path (it delegates to the
# Python guardrail) and has a registration left over from a run before the retire
# existed: the untracked leftovers are retired, the tracked shim is never touched.
@test "python guardrail active: a tracked project-owned .cmd shim does not keep a leftover install" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  _run_configure "--non-interactive"
  local shim="${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.cmd"
  printf '@echo off\r\nrem project shim: delegates to the Python guardrail\r\n' >"${shim}"
  _track .agents/hooks/agy-block-dangerous-git.cmd

  HOME="$(_pyguard_home wired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"tracked in git"* ]]
  [[ "${output}" == *"retiring the legacy"* ]]
  [[ "${output}" != *"differs from the stock CGW copy"* ]]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks.json" ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks/_guardrail_core.sh" ]
  # The tracked shim is unchanged, so a sync commits nothing under .agents/hooks
  [ -z "$(git -C "${TEST_REPO_DIR}" status --porcelain --untracked-files=all -- .agents/hooks.json .agents/hooks)" ]
}

@test "python guardrail active: a tracked hooks.json without a CGW entry is not an install" {
  mkdir -p "${TEST_REPO_DIR}/.agents"
  printf '{"other":{"PreToolUse":[{"matcher":"run_command","hooks":[{"type":"command","command":"keep-me.sh"}]}]}}\n' \
    >"${TEST_REPO_DIR}/.agents/hooks.json"
  _track .agents/hooks.json

  HOME="$(_pyguard_home wired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [ ! -e "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  run ! grep -q "agy-block-dangerous-git" "${TEST_REPO_DIR}/.agents/hooks.json"
}
