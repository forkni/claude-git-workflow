#!/usr/bin/env bats
# tests/integration/cc_guardrail.bats — Tests for cc-block-dangerous-git.sh
# and the configure.sh --skip-cc-guardrail integration.
# Runs: bats tests/integration/cc_guardrail.bats

bats_require_minimum_version 1.5.0
load '../helpers/setup'
load '../helpers/mocks'

GUARDRAIL_SCRIPT="${CGW_PROJECT_ROOT}/hooks/cc-block-dangerous-git.sh"

setup() {
  create_test_repo
  setup_mock_bin
  install_mock_lint
}

teardown() {
  cleanup_test_repo
}

# Helper: pipe a command string into the guardrail as a fake PreToolUse JSON payload
_run_guardrail() {
  local cmd="$1"
  local json
  printf -v json '{"tool_input":{"command":"%s"}}' "${cmd}"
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

# ── Guardrail script: blocked commands ───────────────────────────────────────

@test "blocks raw git commit" {
  _require_jq
  run _run_guardrail "git commit -m 'test'"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"BLOCKED"* ]]
  [[ "${output}" == *"commit_enhanced.sh"* ]]
}

@test "blocks git commit with no args" {
  _require_jq
  run _run_guardrail "git commit"
  [ "${status}" -eq 2 ]
}

@test "blocks --no-verify flag" {
  _require_jq
  run _run_guardrail "git push --no-verify origin main"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"BLOCKED"* ]]
}

@test "blocks --no-verify on commit" {
  _require_jq
  run _run_guardrail "git commit --no-verify -m 'skip hooks'"
  [ "${status}" -eq 2 ]
}

@test "blocks git push --force" {
  _require_jq
  run _run_guardrail "git push --force origin main"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"push_validated.sh"* ]]
}

@test "blocks git reset --hard" {
  _require_jq
  run _run_guardrail "git reset --hard HEAD~1"
  [ "${status}" -eq 2 ]
}

@test "blocks git clean -f" {
  _require_jq
  run _run_guardrail "git clean -fd"
  [ "${status}" -eq 2 ]
}

@test "blocks git branch -D" {
  _require_jq
  run _run_guardrail "git branch -D old-feature"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"branch_cleanup.sh"* ]]
}

@test "blocks raw git worktree remove and points to worktree_manage.sh" {
  _require_jq
  run _run_guardrail "git worktree remove ../wt"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"worktree_manage.sh remove"* ]]
}

@test "blocks git worktree remove --force" {
  _require_jq
  run _run_guardrail "git worktree remove --force ../wt"
  [ "${status}" -eq 2 ]
}

@test "blocks git -C <path> worktree remove" {
  _require_jq
  run _run_guardrail "git -C /repo worktree remove ../wt"
  [ "${status}" -eq 2 ]
}

@test "allows git worktree list, add and prune" {
  _require_jq
  run _run_guardrail "git worktree list"
  [ "${status}" -eq 0 ]
  run _run_guardrail "git worktree add ../wt topic"
  [ "${status}" -eq 0 ]
  run _run_guardrail "git worktree prune"
  [ "${status}" -eq 0 ]
}

@test "allows the CGW worktree_manage.sh remove wrapper" {
  _require_jq
  run _run_guardrail "./scripts/git/worktree_manage.sh remove --execute ../wt"
  [ "${status}" -eq 0 ]
}

@test "blocks git -C with a quoted path before worktree remove" {
  _require_jq
  run _run_guardrail 'git -C \"/repo with spaces\" worktree remove ../wt'
  [ "${status}" -eq 2 ]
}

@test "blocks git short global option before worktree remove" {
  _require_jq
  run _run_guardrail "git -p worktree remove ../wt"
  [ "${status}" -eq 2 ]
}

@test "blocks git global options with separate, attached or escaped arguments" {
  _require_jq
  run _run_guardrail "git -C/repo worktree remove ../wt"
  [ "${status}" -eq 2 ]
  # \\ is the JSON escape for one backslash (the helper embeds the command in raw JSON)
  run _run_guardrail 'git -C /repo\\ with\\ spaces worktree remove ../wt'
  [ "${status}" -eq 2 ]
  run _run_guardrail "git --exec-path /usr/bin worktree remove ../wt"
  [ "${status}" -eq 2 ]
  run _run_guardrail "git --config-env=a=B worktree remove ../wt"
  [ "${status}" -eq 2 ]
}

@test "blocks a CRLF line continuation (jq.exe on Windows emits CRLF)" {
  _require_jq
  # JSON escapes: backslash, CR, LF = a backslash-CR-LF continuation after the command word
  run _run_guardrail 'git reset \\\r\n --hard'
  [ "${status}" -eq 2 ]
}

@test "allows git grep for the worktree remove phrase" {
  _require_jq
  run _run_guardrail "git grep worktree remove"
  [ "${status}" -eq 0 ]
}

@test "blocks git with global options before worktree remove" {
  _require_jq
  run _run_guardrail "git -c core.x=1 --no-pager worktree remove ../wt"
  [ "${status}" -eq 2 ]
}

@test "allows worktree remove text inside a quoted commit message" {
  _require_jq
  run _run_guardrail "./scripts/git/commit_enhanced.sh 'docs: never git worktree remove directly'"
  [ "${status}" -eq 0 ]
}

@test "blocks rm -rf .git" {
  _require_jq
  run _run_guardrail "rm -rf .git"
  [ "${status}" -eq 2 ]
}

@test "blocks rm -rf path/to/.git/" {
  _require_jq
  run _run_guardrail "rm -rf /tmp/repo/.git/"
  [ "${status}" -eq 2 ]
}

@test "blocks git filter-branch" {
  _require_jq
  run _run_guardrail "git filter-branch --tree-filter 'rm -f secrets.txt'"
  [ "${status}" -eq 2 ]
}

@test "blocks git rm -f (working-tree delete)" {
  _require_jq
  run _run_guardrail "git rm -f secrets.toe"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"--cached"* ]]
}

@test "blocks git rm -rf" {
  _require_jq
  run _run_guardrail "git rm -rf build/"
  [ "${status}" -eq 2 ]
}

@test "blocks git rm --force" {
  _require_jq
  run _run_guardrail "git rm --force notes.txt"
  [ "${status}" -eq 2 ]
}

# ── Guardrail script: allowed commands ───────────────────────────────────────

@test "allows commit_enhanced.sh" {
  run _run_guardrail "./scripts/git/commit_enhanced.sh 'feat: add feature'"
  [ "${status}" -eq 0 ]
}

@test "allows git push --force-with-lease" {
  run _run_guardrail "git push --force-with-lease origin main"
  [ "${status}" -eq 0 ]
}

@test "allows git status" {
  run _run_guardrail "git status"
  [ "${status}" -eq 0 ]
}

@test "allows rm -rf .gitignore (not the .git dir)" {
  run _run_guardrail "rm -rf .gitignore"
  [ "${status}" -eq 0 ]
}

@test "allows rm -rf /tmp/foo/.github" {
  run _run_guardrail "rm -rf /tmp/foo/.github"
  [ "${status}" -eq 0 ]
}

@test "allows git checkout mybranch (not a dot)" {
  run _run_guardrail "git checkout main"
  [ "${status}" -eq 0 ]
}

@test "allows git commit-graph write" {
  run _run_guardrail "git commit-graph write --reachable"
  [ "${status}" -eq 0 ]
}

@test "allows git rm --cached (index-only, keeps working-tree copy)" {
  run _run_guardrail "git rm --cached CLAUDE.md"
  [ "${status}" -eq 0 ]
}

@test "allows git rm -f --cached (cached wins over force)" {
  run _run_guardrail "git rm -f --cached x"
  [ "${status}" -eq 0 ]
}

@test "allows git rm without a force flag (git itself guards dirty/added files)" {
  run _run_guardrail "git rm stale.py"
  [ "${status}" -eq 0 ]
}

@test "allows git rm -f mentioned inside a commit message (quote-stripping)" {
  run _run_guardrail "./scripts/git/commit_enhanced.sh 'docs: prefer git rm --cached over git rm -f'"
  [ "${status}" -eq 0 ]
}

# ── Guardrail script: single-invocation scoping (PR #32 review) ─────────────
# Regression tests for the reported bypass: `--cached` was matched against the
# whole command line, so an exemption belonging to a different command could
# satisfy the check for an earlier `git rm -f`. Same defect class covered flags
# not adjacent to their subcommand (tabs, repeated spaces, split clusters).

@test "blocks git rm -f when --cached belongs to a later command" {
  _require_jq
  run _run_guardrail "git rm -f victim.txt; echo --cached"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"--cached"* ]]
}

@test "blocks git rm -f separated by a tab" {
  _require_jq
  # Literal \t (backslash-t), not a real tab byte: the helper embeds this raw
  # into the JSON text, where \t is a valid JSON escape; jq decodes it to an
  # actual tab in COMMAND. A real tab byte here would be invalid JSON (control
  # chars must be escaped) and make jq fail closed-to-open (empty COMMAND).
  run _run_guardrail 'git rm\t-f victim.txt'
  [ "${status}" -eq 2 ]
}

@test "blocks git rm -f separated by repeated spaces" {
  _require_jq
  run _run_guardrail "git rm  -f victim.txt"
  [ "${status}" -eq 2 ]
}

@test "blocks git rm -f as a non-first command in a chain" {
  _require_jq
  run _run_guardrail "echo ok && git rm -f victim.txt"
  [ "${status}" -eq 2 ]
}

@test "blocks git push --force when the flag is not adjacent to push" {
  _require_jq
  run _run_guardrail "git push origin main --force"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"push_validated.sh"* ]]
}

@test "blocks git checkout -- . (split from the discard-all check)" {
  _require_jq
  run _run_guardrail "git checkout -- ."
  [ "${status}" -eq 2 ]
}

@test "blocks git clean -df (reordered flag cluster)" {
  _require_jq
  run _run_guardrail "git clean -df"
  [ "${status}" -eq 2 ]
}

@test "blocks rm -r -f .git (split flags)" {
  _require_jq
  run _run_guardrail "rm -r -f .git"
  [ "${status}" -eq 2 ]
}

@test "blocks git restore --staged --worktree . (worktree still discards)" {
  _require_jq
  run _run_guardrail "git restore --staged --worktree ."
  [ "${status}" -eq 2 ]
}

@test "allows git push --force-with-lease when not adjacent to push" {
  run _run_guardrail "git push origin main --force-with-lease"
  [ "${status}" -eq 0 ]
}

@test "allows rm -rf build && ls .git (segmentation removes the false positive)" {
  run _run_guardrail "rm -rf build && ls .git"
  [ "${status}" -eq 0 ]
}

@test "allows git rm --cached a.txt && echo done (cached still works in a chain)" {
  run _run_guardrail "git rm --cached a.txt && echo done"
  [ "${status}" -eq 0 ]
}

@test "allows git clean -nfd (dry run)" {
  run _run_guardrail "git clean -nfd"
  [ "${status}" -eq 0 ]
}

@test "allows git restore --staged . (index-only, non-destructive)" {
  run _run_guardrail "git restore --staged ."
  [ "${status}" -eq 0 ]
}

# ── Guardrail script: quoted command words and flags ────────────────────────
# Regression tests for the quote bypass: quoted spans used to be deleted before
# matching, so quoting a subcommand or flag hid it while the shell still ran it
# (`git "push" --force` became `git  --force`). Quotes are now removed but their
# content kept as one token, so a quoted word still matches and a quoted
# sentence (a commit message) still cannot.

@test "blocks a quoted subcommand: git \"push\" --force" {
  _require_jq
  run _run_guardrail 'git \"push\" --force'
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"git push --force"* ]]
}

@test "blocks a quoted flag: git push '--force'" {
  _require_jq
  run _run_guardrail "git push '--force'"
  [ "${status}" -eq 2 ]
}

@test "blocks quoted words across the blocked checks" {
  _require_jq
  run _run_guardrail '\"git\" push --force'
  [ "${status}" -eq 2 ]
  run _run_guardrail 'git \"commit\" -m x'
  [ "${status}" -eq 2 ]
  run _run_guardrail 'git reset \"--hard\"'
  [ "${status}" -eq 2 ]
  run _run_guardrail 'git \"branch\" -D x'
  [ "${status}" -eq 2 ]
  run _run_guardrail 'git clean \"-fd\"'
  [ "${status}" -eq 2 ]
  run _run_guardrail 'git \"worktree\" \"remove\" ../wt'
  [ "${status}" -eq 2 ]
  run _run_guardrail "git 'push' origin main '--force'"
  [ "${status}" -eq 2 ]
}

@test "blocks rm -rf on a quoted .git path" {
  _require_jq
  run _run_guardrail 'rm -rf \".git\"'
  [ "${status}" -eq 2 ]
  run _run_guardrail 'rm -rf \"$HOME/repo/.git\"'
  [ "${status}" -eq 2 ]
}

@test "allows blocked phrases inside a quoted sentence" {
  run _run_guardrail './scripts/git/commit_enhanced.sh \"docs: explain git commit workflow\"'
  [ "${status}" -eq 0 ]
  run _run_guardrail 'gh pr create --title \"git reset --hard is dangerous\" --body x'
  [ "${status}" -eq 0 ]
  run _run_guardrail 'echo \"rm -rf .git\"'
  [ "${status}" -eq 0 ]
  run _run_guardrail 'git log --grep \"git commit\"'
  [ "${status}" -eq 0 ]
}

@test "allows separators inside a quoted sentence (no false split)" {
  run _run_guardrail "./scripts/git/commit_enhanced.sh 'fix: a; git push --force | b'"
  [ "${status}" -eq 0 ]
}

@test "allows a quoted multi-line message that mentions blocked commands" {
  # \n is the JSON escape for a newline; the quoted span crosses it.
  run _run_guardrail './scripts/git/commit_enhanced.sh \"fix: guard\n\nnever git push --force\"'
  [ "${status}" -eq 0 ]
}

@test "allows git rm --cached with a quoted force flag" {
  run _run_guardrail 'git rm --cached \"-f\" a.txt'
  [ "${status}" -eq 0 ]
}

@test "allows escaped inner quotes inside a quoted message (backslash is content)" {
  # JSON escaping: \\\" in the bats string is a literal backslash-quote in the command,
  # i.e. the shell command is:  commit_enhanced.sh "say \"git commit is\" dangerous"
  run _run_guardrail './scripts/git/commit_enhanced.sh \"say \\\"git commit is\\\" dangerous\"'
  [ "${status}" -eq 0 ]
  run _run_guardrail './scripts/git/commit_enhanced.sh \"fix: path C:\\\\tmp\\\\ then git push --force\"'
  [ "${status}" -eq 0 ]
}

@test "escaped quote outside quotes does not open a span" {
  _require_jq
  # Shell command:  echo \" git commit -m x   (the \" is a literal quote char; git commit still runs via echo args)
  run _run_guardrail 'echo \\\" git commit -m x'
  [ "${status}" -eq 2 ]
  # Inside single quotes a backslash is literal and the first ' closes:
  #   echo 'a\' git commit    -> git commit is outside the span
  run _run_guardrail "echo 'a\\\\' git commit"
  [ "${status}" -eq 2 ]
}

@test "quoting a single word never changes the verdict (executable is not identified)" {
  # The classifier is position-independent by design (so `env git commit` is
  # caught), which means `echo git commit` is redirected too. Quoting individual
  # words must give the same verdict as the unquoted command the shell runs.
  _require_jq
  run _run_guardrail "echo git commit"
  [ "${status}" -eq 2 ]
  run _run_guardrail "echo 'git' commit"
  [ "${status}" -eq 2 ]
  run _run_guardrail "echo 'git' 'push' '--force'"
  [ "${status}" -eq 2 ]
  run _run_guardrail "echo 'git commit'"
  [ "${status}" -eq 0 ]
}

# ── Guardrail script: fail-open behavior ─────────────────────────────────────

@test "allows command when input JSON is empty" {
  run bash "${GUARDRAIL_SCRIPT}" <<< ""
  [ "${status}" -eq 0 ]
}

@test "allows command when tool_input.command is missing" {
  run bash "${GUARDRAIL_SCRIPT}" <<< '{"tool_input":{}}'
  [ "${status}" -eq 0 ]
}

@test "degrades gracefully and allows through when jq fails (fail-open)" {
  # Shadow jq with a script that exits 1 — simulates broken jq.
  # The guardrail cannot parse the command, so it must allow through (fail-open).
  local fake_jq="${TEST_TMPDIR}/fake-jq-bin"
  mkdir -p "${fake_jq}"
  cat > "${fake_jq}/jq" << 'EOF'
#!/usr/bin/env bash
exit 1
EOF
  chmod +x "${fake_jq}/jq"
  run env PATH="${fake_jq}:${PATH}" bash "${GUARDRAIL_SCRIPT}" <<< \
    '{"tool_input":{"command":"git commit -m test"}}'
  [ "${status}" -eq 0 ]
}

@test "SKIP_CGW_GUARDRAIL=1 bypasses all checks" {
  run env SKIP_CGW_GUARDRAIL=1 bash "${GUARDRAIL_SCRIPT}" <<< \
    '{"tool_input":{"command":"git commit -m test"}}'
  [ "${status}" -eq 0 ]
}

# ── configure.sh integration ─────────────────────────────────────────────────

@test "--skip-cc-guardrail prevents guardrail installation" {
  mkdir -p "${TEST_REPO_DIR}/.claude"
  _run_configure "--non-interactive --skip-cc-guardrail" || true
  # settings.json should either not exist or not contain the guardrail entry
  if [[ -f "${TEST_REPO_DIR}/.claude/settings.json" ]]; then
    ! grep -q "cc-block-dangerous-git" "${TEST_REPO_DIR}/.claude/settings.json"
  fi
}

@test "non-interactive install creates guardrail script in .claude/hooks/" {
  mkdir -p "${TEST_REPO_DIR}/.claude"
  _run_configure "--non-interactive" || true
  [ -f "${TEST_REPO_DIR}/.claude/hooks/cc-block-dangerous-git.sh" ]
}

@test "non-interactive install registers guardrail in .claude/settings.json" {
  mkdir -p "${TEST_REPO_DIR}/.claude"
  _run_configure "--non-interactive" || true
  if [[ -f "${TEST_REPO_DIR}/.claude/settings.json" ]]; then
    grep -q "cc-block-dangerous-git" "${TEST_REPO_DIR}/.claude/settings.json"
  fi
}

@test "configure.sh reports failure and leaves a malformed settings.json untouched" {
  _require_jq
  # Regression: the jq merge result was never checked, so a malformed
  # settings.json left the guardrail unregistered while configure.sh printed [OK].
  mkdir -p "${TEST_REPO_DIR}/.claude"
  printf '{ not json
' >"${TEST_REPO_DIR}/.claude/settings.json"
  run _run_configure "--non-interactive"
  [[ "${output}" == *"Guardrail NOT registered"* ]]
  [[ "${output}" != *"[OK] PreToolUse guardrail registered in"* ]]
  [ "$(cat "${TEST_REPO_DIR}/.claude/settings.json")" == "$(printf '{ not json')" ]
}

@test "settings.json merge preserves existing entries" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.claude"
  # Pre-populate settings.json with an existing entry
  cat > "${TEST_REPO_DIR}/.claude/settings.json" << 'EOF'
{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"existing-hook.sh"}]}]}}
EOF
  _run_configure "--non-interactive" || true
  if [[ -f "${TEST_REPO_DIR}/.claude/settings.json" ]]; then
    grep -q "existing-hook.sh" "${TEST_REPO_DIR}/.claude/settings.json"
    grep -q "cc-block-dangerous-git" "${TEST_REPO_DIR}/.claude/settings.json"
  fi
}

@test "guardrail install is idempotent (no duplicate entries)" {
  mkdir -p "${TEST_REPO_DIR}/.claude"
  _run_configure "--non-interactive" || true
  _run_configure "--non-interactive" || true
  if [[ -f "${TEST_REPO_DIR}/.claude/settings.json" ]]; then
    local count
    count=$(grep -c "cc-block-dangerous-git" "${TEST_REPO_DIR}/.claude/settings.json" || true)
    [ "${count}" -le 1 ]
  fi
}

# ── git-guardrail mod supersedes the legacy Claude Code hook ──────────────────

# Helper: a fake HOME where the mod is deployed. $1=wired (env names the mod) or
# unwired (deployed only). Echoes the home path.
_mod_home() {
  local h="${TEST_TMPDIR}/modhome"
  mkdir -p "${h}/.claude/mods/git-guardrail/.claude-plugin"
  echo '{}' >"${h}/.claude/mods/git-guardrail/.claude-plugin/plugin.json"
  if [[ "${1:-wired}" == "wired" ]]; then
    printf '{"env":{"CLAUDE_CODE_PLUGIN_DIRS":"~/.claude/mods/git-guardrail"}}\n' >"${h}/.claude/settings.json"
  fi
  echo "${h}"
}

@test "mod active: legacy Claude Code guardrail is not installed" {
  mkdir -p "${TEST_REPO_DIR}/.claude"
  HOME="$(_mod_home wired)" _run_configure "--non-interactive"
  [ ! -f "${TEST_REPO_DIR}/.claude/hooks/cc-block-dangerous-git.sh" ]
  [ ! -f "${TEST_REPO_DIR}/.claude/hooks/_guardrail_core.sh" ]
  if [[ -f "${TEST_REPO_DIR}/.claude/settings.json" ]]; then
    ! grep -q "cc-block-dangerous-git" "${TEST_REPO_DIR}/.claude/settings.json"
  fi
}

@test "mod deployed but not wired up: legacy guardrail is still installed" {
  mkdir -p "${TEST_REPO_DIR}/.claude"
  HOME="$(_mod_home unwired)" _run_configure "--non-interactive"
  [ -f "${TEST_REPO_DIR}/.claude/hooks/cc-block-dangerous-git.sh" ]
  grep -q "cc-block-dangerous-git" "${TEST_REPO_DIR}/.claude/settings.json"
}

@test "mod active: an existing legacy install is retired, other hooks kept" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.claude"
  _run_configure "--non-interactive"
  [ -f "${TEST_REPO_DIR}/.claude/hooks/cc-block-dangerous-git.sh" ]
  # Add an unrelated hook next to the legacy one
  local s="${TEST_REPO_DIR}/.claude/settings.json" tmp
  tmp="$(mktemp)"
  jq '.hooks.PreToolUse += [{"matcher":"ExitPlanMode","hooks":[{"type":"command","command":"keep-me.sh"}]}]' "${s}" >"${tmp}"
  mv "${tmp}" "${s}"

  HOME="$(_mod_home wired)" run _run_configure "--non-interactive"
  [ ! -f "${TEST_REPO_DIR}/.claude/hooks/cc-block-dangerous-git.sh" ]
  [ ! -f "${TEST_REPO_DIR}/.claude/hooks/_guardrail_core.sh" ]
  run ! grep -q "cc-block-dangerous-git" "${s}"
  grep -q "keep-me.sh" "${s}"
  jq -e . "${s}" >/dev/null
}

@test "mod active: a customised legacy script is kept with a warning" {
  mkdir -p "${TEST_REPO_DIR}/.claude"
  _run_configure "--non-interactive"
  echo "# local tweak" >>"${TEST_REPO_DIR}/.claude/hooks/cc-block-dangerous-git.sh"

  HOME="$(_mod_home wired)" run _run_configure "--non-interactive"
  [ -f "${TEST_REPO_DIR}/.claude/hooks/cc-block-dangerous-git.sh" ]
  [[ "${output}" == *"differs from the stock CGW copy"* ]]
}

@test "mod active: Antigravity guardrail is unaffected and still blocks" {
  mkdir -p "${TEST_REPO_DIR}/.claude" "${TEST_REPO_DIR}/.agents"
  _run_configure "--non-interactive"
  HOME="$(_mod_home wired)" _run_configure "--non-interactive"

  [ ! -f "${TEST_REPO_DIR}/.claude/hooks/_guardrail_core.sh" ]
  # AGY keeps its own adapter + core copy and its registration
  [ -f "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" ]
  [ -f "${TEST_REPO_DIR}/.agents/hooks/_guardrail_core.sh" ]
  grep -q "agy-block-dangerous-git" "${TEST_REPO_DIR}/.agents/hooks.json"

  _require_jq
  local payload='{"toolCall":{"name":"run_command","args":{"CommandLine":"git commit -m \"x\""}}}'
  run bash "${TEST_REPO_DIR}/.agents/hooks/agy-block-dangerous-git.sh" <<<"${payload}"
  [[ "${output}" =~ \"decision\"[[:space:]]*:[[:space:]]*\"deny\" ]]
}

@test "no-jq settings.json writer emits valid JSON for a command with embedded quotes" {
  _require_jq
  # Regression: the from-scratch printf path interpolated hook_cmd raw, so the
  # local command ("$CLAUDE_PROJECT_DIR"/.claude/hooks/...) produced malformed
  # JSON that Claude Code could not load, while configure.sh reported success.
  local settings_json="${TEST_REPO_DIR}/settings.json"
  local cmd='"$CLAUDE_PROJECT_DIR"/.claude/hooks/cc-block-dangerous-git.sh'
  bash -c "
    ${HIDE_JQ}
    $(guardrail_installer_functions)
    if _guardrail_is_registered cc \"\$1\"; then echo 'already registered'; else _register_guardrail cc \"\$1\" \"\$2\"; fi
  " _ "${settings_json}" "${cmd}"
  jq -e . "${settings_json}" >/dev/null
  local registered
  registered="$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "${settings_json}")"
  [ "${registered}" == "${cmd}" ]
}

@test "registered guardrail path resolves to an existing file (regression: MSYS path conversion)" {
  _require_jq
  # Catches the bug where Git Bash MSYS converts /.claude/... inside a jq --arg
  # value to C:/Program Files/Git/.claude/... when crossing into jq.exe, producing
  # a non-existent path that the previous string-contains test did not detect.
  mkdir -p "${TEST_REPO_DIR}/.claude"
  _run_configure "--non-interactive" || true
  [ -f "${TEST_REPO_DIR}/.claude/settings.json" ] || skip "settings.json not created"

  local registered resolved
  registered="$(jq -r \
    '[.hooks.PreToolUse[]?.hooks[]? | select(.command | contains("cc-block-dangerous-git")) | .command][0] // empty' \
    "${TEST_REPO_DIR}/.claude/settings.json")"
  [ -n "${registered}" ] || {
    echo "No cc-block-dangerous-git entry in settings.json" >&2
    return 1
  }

  # Substitute $CLAUDE_PROJECT_DIR with the actual test repo root, strip quotes
  resolved="${registered//\"\$CLAUDE_PROJECT_DIR\"/${TEST_REPO_DIR}}"
  resolved="${resolved//\$CLAUDE_PROJECT_DIR/${TEST_REPO_DIR}}"
  resolved="${resolved#\"}"
  resolved="${resolved%\"}"

  [ -f "${resolved}" ] || {
    echo "Registered command: ${registered}" >&2
    echo "Resolved path:      ${resolved}" >&2
    echo "File does not exist — MSYS path conversion likely corrupted the registration." >&2
    return 1
  }
}

@test "no-jq settings.json writer replaces an MSYS-corrupted guardrail entry" {
  _require_jq
  command -v python3 >/dev/null 2>&1 || command -v python >/dev/null 2>&1 || skip "requires python"
  # Regression: the no-jq idempotency check grepped for any
  # "cc-block-dangerous-git" string, so a Git-Bash-mangled entry
  # (C:/Program Files/Git/.claude/hooks/...) counted as "already registered"
  # and was never repaired. The jq path excludes such entries; this path must
  # too, so the python merge below it can replace the broken command.
  local settings_json="${TEST_REPO_DIR}/settings.json"
  cat >"${settings_json}" <<'JSON_EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [{"type": "command", "command": "C:/Program Files/Git/.claude/hooks/cc-block-dangerous-git.sh"}]
      }
    ]
  }
}
JSON_EOF
  local cmd='"$CLAUDE_PROJECT_DIR"/.claude/hooks/cc-block-dangerous-git.sh'
  run bash -c "
    ${HIDE_JQ}
    $(guardrail_installer_functions)
    if _guardrail_is_registered cc \"\$1\"; then echo 'already registered'; else _register_guardrail cc \"\$1\" \"\$2\"; fi
  " _ "${settings_json}" "${cmd}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"already registered"* ]]
  jq -e . "${settings_json}" >/dev/null
  [ "$(jq '[.hooks.PreToolUse[].hooks[].command] | length' "${settings_json}")" -eq 1 ]
  [ "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "${settings_json}")" == "${cmd}" ]
}

@test "install copies the shared guardrail core next to the adapter and the smoke test blocks" {
  _require_jq
  mkdir -p "${TEST_REPO_DIR}/.claude"
  run _run_configure "--non-interactive"
  [ -f "${TEST_REPO_DIR}/.claude/hooks/_guardrail_core.sh" ]
  [[ "${output}" == *"Smoke test passed: registered command blocks raw git commit"* ]]
}

@test "adapter without its core fails open with a warning" {
  _require_jq
  local lone="${TEST_REPO_DIR}/lone"
  mkdir -p "${lone}"
  cp "${GUARDRAIL_SCRIPT}" "${lone}/"
  run bash "${lone}/cc-block-dangerous-git.sh" <<<'{"tool_input":{"command":"git commit -m x"}}'
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"_guardrail_core.sh not found"* ]]
}

@test "reconfigure keeps working from a pre-core installed guardrail when hooks/ is gone" {
  _require_jq
  # Upgrade path: the staging hooks/ dir was cleaned up after an older install,
  # so configure.sh falls back to the installed, self-contained script, which
  # has no core next to it and does not need one.
  local fake_cgw="${TEST_REPO_DIR}/fake_cgw"
  mkdir -p "${fake_cgw}/scripts/git" "${TEST_REPO_DIR}/.claude/hooks"
  printf '#!/usr/bin/env bash\ncat >/dev/null\necho "BLOCKED: legacy" >&2\nexit 2\n' \
    >"${TEST_REPO_DIR}/.claude/hooks/cc-block-dangerous-git.sh"
  run bash -c "
    SCRIPT_DIR='${fake_cgw}/scripts/git'
    PROJECT_ROOT='${TEST_REPO_DIR}'
    $(guardrail_installer_functions)
    _install_cc_guardrail local
  "
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"_guardrail_core.sh not found"* ]]
}

@test "registrar writes a valid entry into a 0-byte settings.json (jq present)" {
  _require_jq
  # Regression: with jq, an empty (0-byte) settings.json went through the jq
  # merge, which emits nothing for empty input -- the file stayed empty while
  # the installer printed "[OK] ... registered".
  local f="${TEST_REPO_DIR}/settings.json"
  : >"${f}"
  run bash -c "
    $(guardrail_installer_functions)
    _register_guardrail cc \"\$1\" '\"\$CLAUDE_PROJECT_DIR\"/.claude/hooks/cc-block-dangerous-git.sh'
  " _ "${f}"
  [ "${status}" -eq 0 ]
  jq -e '.hooks.PreToolUse[0].hooks[0].command | contains("cc-block-dangerous-git")' "${f}" >/dev/null
}

@test "mod active: a tracked install is kept, not retired (ADR-0009)" {
  mkdir -p "${TEST_REPO_DIR}/.claude"
  _run_configure "--non-interactive"
  git -C "${TEST_REPO_DIR}" add -f -- .claude/settings.json .claude/hooks
  git -C "${TEST_REPO_DIR}" -c core.hooksPath=/dev/null commit --quiet -m "chore: track .claude guardrail"

  HOME="$(_mod_home wired)" run _run_configure "--non-interactive"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"retiring the legacy"* ]]
  [[ "${output}" == *"tracked in git"* ]]
  [ -f "${TEST_REPO_DIR}/.claude/hooks/cc-block-dangerous-git.sh" ]
  grep -q "cc-block-dangerous-git" "${TEST_REPO_DIR}/.claude/settings.json"
}
