# CGW Domain Glossary

Terms defined here pin the language used in architecture reviews, code comments, and PR descriptions. When a term appears in code, use the spelling here exactly.

---

## conflict policy

The deterministic mapping from a `git status --short` two-letter porcelain pair → (category, auto-resolve action OR halt template).

**Porcelain pair semantics** (column 1 = index/staging state, column 2 = working-tree state):

| Pair | Category | Disposition |
|------|----------|-------------|
| `DU` | modify/delete | Halt: accept deletion (`git rm`) or keep theirs (`git add`); opt-in `CGW_AUTO_RESOLVE_MODIFY_DELETE=1` auto-`git rm`s text files only (ADR 0005) |
| `DD` | both deleted | Auto-resolve: `git rm` |
| `UU` | both modified | Halt: content conflict, manual edit required |
| `AU` | add/unmerged | Halt: add-side conflict |
| `AA` | both added | Halt: add-side conflict |
| `UD` | deleted by them | Halt: accept deletion (`git rm`) or keep ours (`git add`) |
| `AD` | added by us, deleted by theirs | Halt: keep-ours vs keep-theirs |
| `DA` | deleted by us, added by theirs | Halt: keep-ours vs keep-theirs |

**Implementation seam**: `cgw_classify_conflicts` (pure classifier, injectable fixture) and `cgw_resolve_safe_conflicts` (impure resolver, owns halt messages and op-specific recovery footers) in `scripts/git/_lib_conflict.sh` (sourced by `_common.sh`).

**Callers**: `merge_with_validation.sh`, `cherry_pick_commits.sh` (both use `cgw_resolve_safe_conflicts`); `rebase_safe.sh` (read-only — uses `cgw_classify_conflicts` + `cgw_print_conflict_summary` for display only, never auto-resolves mid-rebase).

---

## local-only file

A file or directory that must never be committed to the remote repository. Configured via `CGW_LOCAL_FILES` in `.cgw.conf`. Match contract: literal name or trailing-slash directory entry, anchored on both ends — no globs, no substring matches.

**Implementation seams & enforcement boundaries**:

- `cgw_is_local_file` / `cgw_filter_local_files` / `cgw_guard_incoming_local_files` in `scripts/git/_common.sh`.
- `commit_enhanced.sh`: automatically unstages tracked modifications via `unstage_local_only_files` before every commit. If the resulting Index has no remaining changes, the commit exits cleanly as a no-op with an explicit exclusion notice.
- `merge_with_validation.sh`: inspects the incoming revision range (`HEAD..<source>`) for any commits introducing local files, aborting *before* taking a pre-merge backup tag.
- `cherry_pick_commits.sh`: inspects the target commit (or explicit `--only` file subset) and refuses the cherry-pick before taking a backup tag.
- `undo_last.sh amend-message`: inspects staged Index entries and hard-refuses if any local-only files are staged, preventing accidental inclusion into HEAD.

---

## lint pipeline

The shared module responsible for running lint, format, and markdownlint tool binaries against staged or modified files. Lives in `scripts/git/_lib_lint.sh` (sourced by `_common.sh`) and is reused by `commit_enhanced.sh`, `check_lint.sh`, `fix_lint.sh`, and the pre-commit hook. Typecheck (`cgw_run_typecheck` below) is a sibling seam in the same file but is deliberately whole-project, not staged/modified-scoped — see its bullet for why.

- `cgw_lint_plan <check|fix> [flags…]` — pure query planning which lint pipeline steps run and why. Returns a line-delimited stream of `step:action:reason` entries (`lint`, `format`, `markdown`, `typecheck`). Unifies skip-folding across all callers: `CGW_SKIP_LINT=1` (or `--skip-lint`) acts as an umbrella skip for all steps, while individual skips (`CGW_SKIP_MD_LINT=1`, `CGW_SKIP_TYPECHECK=1`) gate specific stages.
- `cgw_resolve_lint_binary <cmd>` — pure venv-aware path resolver. Given a binary name (e.g., `ruff`), returns the absolute venv path when it exists, or the bare name for system PATH lookup. Reads `PYTHON_BIN` / `PYTHON_EXT` (pre-populated by `get_python_path`). No side effects.
- `run_tool_with_logging <section-name> <logfile> <cmd> [args…]` — runs a tool, captures stdout+stderr, writes to the named log section via `log_section_start`/`log_section_end`, returns the tool's exit code. Used by all lint/format/markdownlint invocations.
- `cgw_run_lint_check [--mode <logged|plain>] [--result-var <var>] [files…]` — runs `CGW_LINT_CMD` with `CGW_LINT_CHECK_ARGS` (and optional file list). Supports output mode and returns `name:status:count` in the result variable. Skips silently when `CGW_SKIP_LINT=1` or `CGW_LINT_CMD` is empty.
- `cgw_run_format_check [--mode <logged|plain>] [--result-var <var>] [files…]` — runs `CGW_FORMAT_CMD` with `CGW_FORMAT_CHECK_ARGS`. Supports output mode and returns `name:status:count` in the result variable. Skips silently when `CGW_FORMAT_CMD` is empty.
- `cgw_run_lint_fix [files…]` — bundled lint+format fix: runs lint `--fix` then format `--fix` in sequence. Skips silently when both CMDs are empty.
- `cgw_run_markdownlint_check [--mode <logged|plain>] [--result-var <var>] [files…]` — runs `CGW_MARKDOWNLINT_CMD` with `CGW_MARKDOWNLINT_ARGS`. Supports output mode and returns `name:status:count` in the result variable. Skips silently (returns 0) when `CGW_SKIP_MD_LINT=1` or `CGW_MARKDOWNLINT_CMD` is empty. Returns 0 on clean pass, 1 when markdown formatting violations are matched (`TOOL_ERROR_COUNT > 0`), and 2 on tool infrastructure crash (`exit_code != 0` with `TOOL_ERROR_COUNT == 0`, e.g. Node RegExp `v` syntax error). Auto-detection in `_config.sh` (`_cgw_detect_markdownlint`) probes Node capability (`node -e 'new RegExp("","v")'`) before selecting the `npx` fallback, failing open to empty when Node is absent or < 20.
- `cgw_run_typecheck [--mode <logged|plain>] [--result-var <var>]` — runs `CGW_TYPECHECK_CMD` with `CGW_TYPECHECK_CHECK_ARGS`, overriding `CGW_TOOL_ERROR_REGEX` (as a `local`, dynamically scoped) to a pattern matching mypy/pyright/tsc/pyrefly diagnostic shapes instead of the ruff-shaped default. Supports output mode and returns `name:status:count` in the result variable. Skips silently when `CGW_SKIP_TYPECHECK=1`, `CGW_SKIP_LINT=1`, or `CGW_TYPECHECK_CMD` is empty. Always whole-project (no file-list parameter) — a type checker resolves imports across the whole project, so there is no honest way to scope it to staged/modified files. Call sites: advisory in `hooks/pre-commit` (skipped there, like lint and format, under `CGW_SKIP_LINT=1`); **blocking** in `check_lint.sh` (and therefore `push_validated.sh`, which delegates its pre-push lint check to `check_lint.sh`); not called under `check_lint.sh --modified-only`/`--md-only`; absent from `commit_enhanced.sh` entirely on purpose (see **validated path set** below for why whole-project scope can't feed that guard).
- `cgw_strip_path_arg <args-string>` — strips the trailing path token from a CGW args string (the `${ARGS% *}` idiom). Used when a file list is passed explicitly so the default path token doesn't conflict.
- `cgw_modified_files_for_lint` — returns the space-separated list of `.py` files modified vs HEAD (for `--modified-only` mode in `check_lint.sh` / `fix_lint.sh`).
- `cgw_paths_diverging_from_index` — the general divergence core, reading paths from stdin. Emits the subset whose working-tree content (what the checks above validate) differs from its staged blob (what `git commit` records). Primary detection via `git hash-object --path=<f> <f>` vs `git rev-parse :<f>` — immune to skip-worktree/assume-unchanged, unlike `git diff`. But `hash-object` never reads the index, so on a file whose index blob already has CRLF (`git add` preserves that forever — see `cgw_crlf_in_index_files`), it renormalizes to LF and permanently disagrees with a byte-identical, `git add`-clean disk file. A hash-object mismatch is arbitrated via index-aware `git diff --quiet` (using `cgw_path_is_diff_blind` to skip that arbitration on skip-worktree/assume-unchanged paths, where `git diff` can't see the truth) before being reported. Fails closed: a staged path missing from the working tree is reported as diverged, not skipped.
- `cgw_lint_files_diverging_from_index` — thin wrapper: `cgw_staged_files_for_lint | cgw_paths_diverging_from_index`. Scoped to lint-eligible files only.
- `cgw_staged_paths_diverging_from_index` — wrapper over `cgw_paths_diverging_from_index` scoped to ALL staged (add/copy/modify/rename) paths, not just lint-eligible ones. Backs `commit_enhanced.sh`'s up-front **partial stage** snapshot (see below).
- `cgw_validated_path_set` — see **validated path set** below.
- `cgw_path_is_diff_blind <path>` — true when `git ls-files -v` tags `<path>` assume-unchanged (lowercase) or skip-worktree (`S`), meaning `git diff`/`git status` report it clean regardless of disk content.
- `cgw_crlf_in_index_files` — advisory scan (used by `repo_health.sh`, not the commit gate): emits tracked paths whose index blob still holds CRLF the repo's current filters would strip, i.e. `git add --renormalize` has never been run on them.

Backs the `[3.5]` congruence guard in `commit_enhanced.sh`, which runs once after both the lint/format and markdown auto-fix blocks and closes the "validated the working tree, committed a different blob" bug class. `CGW_ALLOW_STAGED_DIVERGENCE=1` opts a genuine `--staged-only` commit out of the guard's fail-closed default; see **whole-file staging intent** below for when the guard re-stages instead of failing.

**Callers**: `commit_enhanced.sh` (lint check, format check, markdownlint, auto-fix loop, partial-stage snapshot, `[3.5]` congruence guard), `check_lint.sh`, `fix_lint.sh` (including their `--modified-only` modes, which pass the modified-file list), `hooks/pre-commit` (non-blocking advisory lint and format checks on staged files).

---

## partial stage

A staged file whose index blob deliberately differs from its working-tree content — the moral equivalent of `git add --patch` picking one hunk and leaving the rest unstaged. CGW must never collapse one whole onto the working tree: doing so would silently absorb unstaged content (including another process's concurrent, deliberately-unstaged edits) into the commit.

**Implementation seam**: detected via `cgw_staged_paths_diverging_from_index` in `scripts/git/_lib_lint.sh`. `commit_enhanced.sh` snapshots the result once staging is final for the run (`partially_staged_files`), alongside the full staged-file snapshot (`originally_staged_files`), so a later auto-fix re-stage can skip exactly those paths instead of promoting them whole.

**Callers**: `commit_enhanced.sh`'s `_restage_after_fix` (skips every path in the snapshot, printing which ones it left alone).

---

## validated path set

The exact staged paths a `commit_enhanced.sh` run's code-quality gate actually validated this run: staged `CGW_LINT_EXTENSIONS` files, but only when a code checker is actually configured (`CGW_LINT_CMD` or `CGW_FORMAT_CMD` non-empty), plus staged `*.md` files when markdownlint genuinely ran. Markdown is excluded when any of: the caller's `md_skipped` argument is `1`, `CGW_SKIP_MD_LINT` is `1`, or `CGW_MARKDOWNLINT_CMD` is empty. Divergence in a staged file *outside* this set is ordinary partial staging CGW never inspected, not a validation gap — it must not be re-staged or reported.

**Implementation seam**: `cgw_validated_path_set [md_skipped]` in `scripts/git/_lib_lint.sh`. `md_skipped` defaults to `0` ("markdown ran") when omitted — the conservative direction, since over-reporting divergence fails a commit closed while under-reporting would commit unvalidated content silently.

**Callers**: the `[3.5]` congruence guard in `commit_enhanced.sh`, run once after both the lint/format and markdown auto-fix blocks so one check covers both paths. `commit_enhanced.sh` passes its `skip_md_lint` local explicitly (`main()` into `_step_code_quality`, which hosts the guard) into `_congruence_guard <md_skipped> <whole_file_intent>`, which uses that one argument for both detection and re-verify, rather than writing it back into `CGW_SKIP_MD_LINT` — the local is invisible to this script-level function otherwise, and a writeback risks leaking into `git commit`'s subprocess/hooks if the caller's environment already exported the var.

---

## whole-file staging intent

The assumption that a path is meant to be staged in full, not by hunk — true of `--only <pathspec>` (explicit whole-path `git add`) and bulk/`--all` mode (`git add -u`), false of a genuine `--staged-only` commit where the user (or a concurrent process) ran `git add --patch` on purpose. The `[3.5]` congruence guard uses this to decide its response to a diverging validated file: whole-file-intent modes get an automatic re-stage and re-verify (`effective_staged_only == 0 || only_paths non-empty`); staged-only mode without `--only` fails closed instead, since re-staging there would defeat a deliberate **partial stage**.

**Implementation seam**: `whole_file_intent`, computed in `commit_enhanced.sh`'s `_step_code_quality` from `effective_staged_only` (itself from the pure `_effective_staged_only` decider, evaluated in `main()`) and the `--only` path count (`only_paths`), and passed to `_congruence_guard`.

**Callers**: `commit_enhanced.sh`'s `[3.5]` congruence guard only — `_restage_after_fix` does not need this distinction because it already skips partial stages unconditionally via its own snapshot.

---

## commit-message format

The conventional-commit grammar enforced on every `commit_enhanced.sh` invocation and every commit in the pre-push hook range, with two exemptions: commits on a [[freeform-message branch]] (and even there, never on the source, target, or a protected branch), and merge-conclusion commits — with `MERGE_HEAD` set, `commit_enhanced.sh` uses git's prepared merge message (or an explicit override) verbatim, since a merge subject describes *what was merged* and has no change type; `hooks/pre-push` exempts merge commits by parent count for the same reason. Format: `<type>: <description>` where `<type>` is drawn from the built-in set (`feat|fix|docs|chore|test|refactor|style|perf`) plus any `CGW_EXTRA_PREFIXES` configured in `.cgw.conf`. An **autosquash subject** (`fixup! <subject>`, `squash! <subject>`, `amend! <subject>`, markers nested any number of times) is valid when `<subject>` is: it is what `git commit --fixup` writes and what `rebase_safe.sh --autosquash` folds away. The subject-length caps measure the text after the first colon, so the markers do not count. `hooks/pre-push` refuses an autosquash commit on a guarded branch (source, target or protected): it must be squashed before it reaches one.

**Implementation seam**: the gates call two functions in `scripts/git/_common.sh`, which together are the commit-message policy:

- `cgw_commit_message_mode <branch>` decides which policy applies and sets `CGW_MSG_MODE` (`freeform` or `conventional`) and `CGW_MSG_GLOB_IGNORED` (`1` when a freeform glob matched but a guarded branch refused it). No output.
- `cgw_check_commit_message <msg>` gives the **verdict** under that mode: `0` acceptable, `1` the delegated `CGW_FREEFORM_MESSAGE_CHECK` rejected it, `2` the conventional grammar is not met. No output of its own.

Both build on `cgw_validate_commit_message <msg>`, the pure grammar predicate (returns 0 on match, 1 otherwise; it removes leading autosquash markers first). `cgw_is_autosquash_subject <msg>` is the predicate `hooks/pre-push` uses for the guarded-branch refusal. Each gate owns its wording and its response to a verdict, and the merge-commit skip (`commit_enhanced.sh` by `MERGE_HEAD`, `hooks/pre-push` by parent count). Skipped on [[freeform-message branch|#freeform-message-branch]]es — see below.

**Callers**: `commit_enhanced.sh` (step [5]), `undo_last.sh` (amend-message path), `hooks/pre-push` (all commits in push range).

---

## freeform-message branch

A branch whose name matches `CGW_FREEFORM_MESSAGE_BRANCHES` (space-separated bash globs, e.g.
`"up/*"`) — typically a branch that targets another project's own commit-message convention,
such as an upstream PR branch on a fork. On a matching branch, the conventional-commit-format
check and the subject hard-length cap above are not enforced (the hard cap becomes an advisory
tip instead of a block; the soft-length tip still prints). Everything else stays fully
enforced: local-only-file guard, lint/format, protected-branch rules, backup tags, force-push
protection. `commit_enhanced.sh` remains the only sanctioned commit path — `--no-verify` and
raw `git commit`/`git push` are not re-permitted.

**Guard-proof, by design.** A glob match alone is never enough: the source, target, and any
`CGW_PROTECTED_BRANCHES` entry are hard-refused regardless of how broad the glob is — even
`CGW_FREEFORM_MESSAGE_BRANCHES="*"` has no effect on them. This is what keeps the escape hatch
from silently disabling the policy it's meant to carve a narrow exception into. Each call site
that hits the guard prints a one-line notice (`... is a protected/source/target branch;
CGW_FREEFORM_MESSAGE_BRANCHES ignored`) and falls through to the normal
`cgw_validate_commit_message` path.

Optionally, `CGW_FREEFORM_MESSAGE_CHECK` names a command (e.g. the target project's own
`commit-msg` hook) run against the full message instead of skipping validation outright — the
command receives the message as a file path in `$1` and its own exit code/output governs
accept or reject.

**Implementation seam**: `cgw_branch_matches_freeform_glob <branch>` (pure glob predicate, no
guard) and `cgw_branch_is_guarded <branch>` (exact match against `CGW_SOURCE_BRANCH`,
`CGW_TARGET_BRANCH`, `CGW_PROTECTED_BRANCHES`) in `scripts/git/_common.sh` compose into
`cgw_branch_is_freeform <branch>` (glob match AND NOT guarded) — the predicate call sites use
directly. `cgw_freeform_message_check <msg>` runs the optional delegated check. Settings in
`scripts/git/_config.sh`.

**Callers**: same call sites as [[commit-message format]] above — each calls
`cgw_commit_message_mode` first, then `cgw_check_commit_message`, which runs
`cgw_freeform_message_check` instead of `cgw_validate_commit_message` in `freeform` mode (the
caller prints the guard notice above when `CGW_MSG_GLOB_IGNORED` is `1`). `hooks/pre-push` derives
the branch from the remote ref alone (`refs/heads/*` only) — a tag or other non-branch push
target is never exempt, since falling back to the local ref would let a branch's exemption leak
onto an unrelated tag push. The hook also narrows its "already pushed ⇒ already vetted"
`--not --remotes` exclusion: when the push destination is not itself freeform, only
remote-tracking refs whose branch name does *not* match a freeform glob are excluded from the
check, so a non-conventional commit that only ever reached a protected branch by way of a
freeform branch (e.g. merged from `up/x` into `development`) is still validated instead of
silently inheriting `up/x`'s exemption.

**Rollout note**: opt-in, no default (see `cgw.conf.example`). The code path (updated scripts +
hooks) reaches every consumer project via `cgw-install.cmd` / `cgw-batch-install.cmd`
automatically (a customised hook excepted — see **stock hook**), but `cgw-batch-install.cmd` never writes `.cgw.conf` — an already-installed
project only gets these two variables if added to its `.cgw.conf` by hand, or via
`configure.sh --reconfigure`. See "Batch-updating multiple projects" in `docs/installation.md`.

---

## head remote

The remote that holds the source branch of a PR. It is always `CGW_REMOTE`. For a fork, it is
the fork itself.

## base remote

The remote of the repo that receives a PR. By default it is the [[head remote]]. A caller names a
different one for each PR; it is never a project-wide setting, because one fork opens PRs both
into itself and into its upstream.

## cross-repo PR

A PR whose [[base remote]] and [[head remote]] resolve to different GitHub repos, such as a
fork's `up/*` branch going to the upstream project. Its head is named `<head-owner>:<branch>`,
so the source and target may share a branch name. Its checks run in the base repo, where a
maintainer can hold them, so "no CI verdict" is an expected outcome and not a fault of the fork.

---

## config registry

The single list of `CGW_*` settings and their facts: `name|default|kind|empty|scope`, where *kind* is `str`, `bool`, `int`, `enum:a/b`, or `computed` (default derived from the repo or other settings — target branch, markdownlint detection, protected branches, merge-conflict style); *empty* is `keep` (an explicit `CGW_X=""` is honoured, e.g. to disable a tool) or `fill` (empty falls back to the default); *scope* is `conf` (persistent — `.cgw.conf`, `cgw.conf.example`, docs table) or `env` (per-run switch — docs table only).

**Implementation seam**: `_CGW_REGISTRY` / `cgw_config_registry` and `_cgw_apply_registry_defaults` in `scripts/git/_config.sh` — applies every non-computed default after env + `.cgw.conf` resolution and validates by kind. Adding a setting starts with a row here; `tests/unit/config_registry.bats` then fails until `cgw.conf.example`, the `docs/configuration.md` options table, the `configure.sh` generator and any inline `${CGW_X:-default}` fallback agree with it. The explanatory prose in each of those stays hand-written.

**Callers**: `_config.sh` (sourced by every script and hook via `_common.sh`); the parity tests.

---

## backup tag

An annotated git tag recording the state of a branch immediately before a mutating CGW operation. Format: `pre-<op>-<YYYYMMDD_HHMMSS>-<pid>`. Created by `cgw_create_backup_tag <op>` before any merge, cherry-pick, rebase, bisect, or undo-commit. Enables `git reset --hard <tag>` rollback. Rollback and recover only *consume* backup tags; they never create one for the branch they rewrite.

**Implementation seam**: `cgw_create_backup_tag` / `cgw_list_backup_tags` in `scripts/git/_common.sh`.

---

## reset point

The commit a hard rollback moves the branch to. Distinct from the **merge under revert**: the merge commit that a revert-mode rollback undoes by adding a new commit. A [[backup tag]] is only ever a candidate *reset point* -- never a merge to revert -- and is offered automatically only when it is the first parent of `HEAD`. Reverting `HEAD~1` instead of the intended merge is the failure this split exists to prevent.

**Implementation seam**: `_rb_classify_tag` / `_rb_parent_count` in `scripts/git/rollback_merge.sh`.

---

## reconcile

What an operator does when a protected branch has diverged from its remote: sync refuses to rewrite it, so local and remote commits are brought together deliberately (push the local commits first, merge the remote in, or reset to the remote after taking a [[backup tag]]).

**Callers**: `sync_branches.sh`.

---

## interactive confirmation

The shared module for all binary yes/no confirmation prompts in CGW scripts. Concentrates a seam previously scattered across 35+ inline `read -r -p` sites in 15 scripts, with inconsistent non-interactive policy at each site.

**Implementation seam**: `cgw_confirm <prompt> [options]` in `scripts/git/_common.sh`.

- Default mode: reads a line from stdin; `yes` → returns 0, anything else → returns 1.
- `--default yes|no`: maps an empty answer to confirmed or denied.
- `--literal-token TOKEN`: requires the literal token (e.g., `CLEAR`, `FORCE`, `ROLLBACK`) instead of `yes/no` — used for destructive-operation double-confirms.
- `--non-interactive abort|accept|deny`: explicit non-interactive policy declared at the call site. When `CGW_NON_INTERACTIVE=1`: `abort` prints a message and exits 1; `accept` returns 0; `deny` returns 1. Both are silent unless an answer was piped in: then the answer is ignored, and one notice says so. `CGW_NON_INTERACTIVE` is resolved once, in config resolution: a non-empty value in the environment (a per-run switch, not a `.cgw.conf` setting) wins, otherwise it is `1` when stdin is not a terminal. Scripts and `cgw_confirm` read the flag; neither tests the TTY.

**Callers**: every binary confirmation prompt in `bisect_helper.sh`, `branch_cleanup.sh`, `cherry_pick_commits.sh`, `commit_enhanced.sh`, `configure.sh`, `create_release.sh`, `merge_docs.sh`, `merge_with_validation.sh`, `push_validated.sh`, `rebase_safe.sh`, `rollback_merge.sh`, `setup_attributes.sh`, `stash_work.sh`, `sync_branches.sh`, `undo_last.sh`. The 3-way `(yes/no/skip)` prompt in `commit_enhanced.sh` stays inline — the helper is binary only.

---

## agent harness

An AI coding agent host that CGW integrates with: today Claude Code (`cc`, `.claude/`) and Antigravity (`agy`, `.agents/`, `~/.gemini/config/`). Each harness gets a skill, a slash command, and a **guardrail**.

**Implementation seam**: in `scripts/git/configure.sh`, `_harness_spec <host> <field>` holds where each harness keeps the skill, command and guardrail (local and `--global`), how its slash command is laid out (`file` for Claude Code, `skill` for Antigravity), and the wording `configure.sh` uses for it; `_guardrail_spec` holds the guardrail-registration facts. `_install_harness_skill` and `_offer_harness_install` (the explain → default → confirm → install step `main()` runs per harness, per skill/guardrail) read the spec; only the host-specific hook command strings stay in `_install_cc_guardrail` / `_install_agy_guardrail`. Adding a harness means spec rows, an adapter, a guardrail installer, and one `_offer_harness_install` line per step. Use the short ids `cc` / `agy` in code and flags (`--skip-cc-guardrail`, `--skip-agy-guardrail`).

---

## guardrail

An agent-harness PreToolUse hook that inspects each shell command an agent is about to run and blocks the raw git operations CGW exists to wrap (`git commit`, `git push --force`, `git reset --hard`, `--no-verify`, …), redirecting the agent to the matching CGW script. Defense-in-depth, not a sandbox: the git hooks remain the enforcement layer, and every guardrail fails open (with a warning) when it cannot classify — jq missing, core missing, unparseable input.

**Implementation seam**: `cgw_guardrail_classify <command>` in `hooks/_guardrail_core.sh` — pure classifier (no stdin, no jq, no exit); returns 0 to allow, or 1 with the matched pattern and redirect guidance on stdout. Each harness has a thin adapter that owns only stdin parsing and that harness's allow/deny protocol, and sources the core from its own directory:

- `hooks/cc-block-dangerous-git.sh` — Claude Code (`tool_input` payload; block = exit 2 + stderr).
- `hooks/agy-block-dangerous-git.sh` — Antigravity (`toolCall` payload; block = `{"decision":"deny"}` on stdout), reached on Windows through the `hooks/agy-block-dangerous-git.cmd` runner.

Both adapters currently accept both payload shapes; they differ only in which shape wins when a payload carries both, and in the response to an unrecognized shape.

**Registration seam**: in `scripts/git/configure.sh`, `_guardrail_spec <host> <field>` is the per-harness table (settings-file keys, matcher, command marker, known-bad substrings); `_guardrail_is_registered <host> <json>` (query) and `_register_guardrail <host> <json> <cmd>` (modifier: drop stale CGW entries, keep all others, append) apply it identically through every backend — fresh write, jq, python, manual instructions. Adding a harness means adding its rows to the table, an adapter, and an installer that supplies paths and a smoke test.

**Callers**: the two adapters. Installed (adapter + core, side by side) by `configure.sh` (`_install_cc_guardrail`, `_install_agy_guardrail`, via `_install_guardrail_core` and the registration seam above) and staged by `cgw-install.cmd` / `cgw-batch-install.cmd`. Tests: `tests/integration/guardrail_hosts.bats` holds the shared verdict table run through both adapters and both payload shapes.

---

## superseded guardrail

A project's **guardrail** install that a machine-wide guardrail on this machine replaces (the `git-guardrail` mod for Claude Code, the Python git guardrail for Antigravity). Superseded is a fact about one machine, never about the project.

**Retire**: removing a superseded install from the project, so the machine runs one guardrail, not two. A retire never changes a file that git tracks: a tracked install belongs to every clone. When any part of an install (registration file, adapter, runner, core) is tracked, the whole install is kept and maintained as if nothing superseded it. A tracked runner that differs from the stock CGW runner is project-owned, not a part. A retire acts only on an install that is fully untracked, and never changes a tracked project-owned file next to it.

*Avoid*: uninstall, remove (a retire is conditional and per machine)

---

## remote status

The shared module for querying remote reachability, remote branch existence, and commit distance between two refs. Concentrates a seam previously scattered across ~10 inline `git rev-list --count` and `git ls-remote` call sites in 6+ scripts, several of which were untested (notably `repo_health.sh`).

**Implementation seam** — three silent helpers in `scripts/git/_lib_remote.sh` (sourced by `_common.sh`):

- `cgw_rev_count <base> <tip>` — outputs `git rev-list --count "base..tip"` to stdout; exits non-zero on error (bad refs, git failure). No fallback — callers own their own `|| count=0` or `|| exit 1`. Accepts any git ref (branch names, remote tracking refs, SHAs).
- `cgw_remote_reachable <remote>` — exits 0 if the remote is reachable (probes via `git ls-remote HEAD`), non-zero otherwise.
- `cgw_remote_branch_exists <remote> <branch>` — exits 0 if `<branch>` exists on `<remote>`; builds `refs/heads/<branch>` internally so callers pass plain branch names.

All three helpers are silent: no stdout/stderr beyond `cgw_rev_count`'s count. Callers own all user-facing error messages.

**Callers**: `push_validated.sh` (remote reachability + ahead/behind), `sync_branches.sh` (ahead/behind), `create_pr.sh` (remote branch existence + commit distance), `validate_branches.sh` (ahead/behind), `repo_health.sh` (bidirectional ahead/behind per branch), `rebase_safe.sh` (ahead/behind), `undo_last.sh` (ahead/behind).

---

## stock hook

An installed `.githooks/pre-commit`, `pre-push` or `pre-rebase` whose content (line endings ignored) is byte-identical to some version `hooks/<name>` has held in the [[template source]]'s git history. A stock hook that is not the *current* version is **outdated**: an update replaces it in place and logs which CGW commit it came from, with no `.bak` since the old version is recoverable from that history. Anything else is a **customised hook**: an update keeps it, warns that it differs from the template, and replaces it only under `--overwrite-hooks` (with a `.bak`). Project-specific additions belong in `.githooks/<hook>.local`, which the stock hook runs, so the hook itself can stay stock. When the template source is not a git checkout nothing can be proven stock, so every differing hook is treated as customised.

**Implementation seam**: `_hook_stock_version` and `_install_single_hook` in `scripts/git/configure.sh`; `cgw-batch-install.cmd` echoes the kept-hook warning per project and counts it in its summary. See `docs/adr/0006-refresh-stale-stock-hooks.md`.

---

## tooling copy

A copy of the CGW skill (`SKILL.md` plus `references/*.md`) or of the `/auto-git-workflow-cmd` command that a project tracks in its own repository, for one or more agent harnesses. All tooling copies of a project are meant to hold the same text; the command's links are adapted to the layout it is installed in. A copy that differs from its siblings, or from the [[template source]], is **drifted**. Copies are found by what git tracks, not by configuration, because `.cgw.conf` is never committed and so is invisible to CI.

**Implementation seam**: `_discover_skill_dirs`, `_discover_cmd_files` and `--check` in `scripts/git/sync_cgw_tooling.sh`.

---

## installed hook drift

The state in which the hook git actually runs (`.git/hooks/<name>`) differs from the tracked `.githooks/<name>`, typically because a pull or branch switch changed the tracked file without the install step being re-run. It is advisory: the hook and `repo_health.sh` warn, and nothing is blocked. Distinct from a [[stock hook]] being outdated or customised, which compares a hook with the template's history.

**Implementation seam**: the `cmp` warning at the top of each `hooks/` template; `[7/7] Installed Hooks` in `scripts/git/repo_health.sh`.

---

## build artifact

An untracked path that matches one of `clean_build.sh`'s cleanup patterns (`__pycache__/`, `*.pyc`, `*.tmp`, `*.bak`, `*.toe.bak`, `*.spv`, root `dist/` / `build/`, ...). Only a build artifact is ever removed. A tracked path is source however it is named (`crash.py`, a `Backup/` or `build/` directory with tracked content, a fixture called `*.bak`): it is reported as `[SKIP] tracked` and kept. Tracked means git tracks the path itself or, for a directory, any file under it.

**Implementation seam**: `_is_tracked <path>` (literal pathspec, so glob characters in a name match only themselves) and `_clean_item <execute> <file|dir> <path>` in `scripts/git/clean_build.sh`; every deletion loop goes through `_clean_item`.

---

## template source

The external or repository directory tree containing the canonical template assets (`hooks/`, `skill/`, `command/`, `templates/`) copied into a consumer project's runtime configuration (git hooks in `.git/hooks/` and `.githooks/`, agent skills in `.claude/skills/` and `.agents/skills/`, slash commands in `.claude/commands/` and `.agents/skills/`, markdownlint in `.markdownlint.json`). Decoupled from the target repository root to eliminate temporary in-repo staging and accidental directory pollution.

**Implementation seam**: Resolved in `scripts/git/configure.sh` via a deterministic priority chain:

1. `--template-dir <path>` CLI flag.
2. `CGW_TEMPLATE_DIR` environment variable.
3. Sibling/parent source check (`${SCRIPT_DIR}/../../hooks`, etc., active when running inside the CGW source repository itself).
4. Already-installed asset fallback (retaining or validating existing target configurations when no template source is provided).

Legacy in-repo staging directories (`hooks/`, `skill/`, `command/`, `templates/` in the project root containing only CGW template artifacts) are automatically pruned by `_cleanup_legacy_artifacts` in `scripts/git/configure.sh` when running in a consumer project.

**Callers**: `scripts/git/configure.sh` (`_install_hook`, `_install_harness_skill`, `_install_markdownlint_config`, `_cleanup_legacy_artifacts`), `cgw-install.cmd`, `cgw-batch-install.cmd`.

---

## operation preconditions

The shared module responsible for asserting repository invariants (working tree cleanliness and branch protection policies) before mutating git state. Concentrates tree-cleanliness predicates and protected-branch set evaluations previously scattered across mutating wrappers.

**Implementation seams** in `scripts/git/_common.sh`:

- `cgw_require_clean_tree [--on-dirty <fail|stash|confirm-abort|confirm-stash>]` — verifies that the working tree has no uncommitted tracked changes and that no `skip-worktree` or `assume-unchanged` paths have diverged from HEAD (closing the `diff-index` blindness gap). Untracked files are excluded by default so scratch files never block clean operations. Dispatches the named on-dirty policy:
  - `fail`: prints explanatory recovery guidance and exits non-zero.
  - `stash`: creates an automatic stash and sets a sentinel so callers can restore state upon completion.
  - `confirm-abort`: prompts the user interactively to confirm proceeding with dirty state; aborts in non-interactive mode.
  - `confirm-stash`: prompts to stash dirty changes before proceeding; aborts if declined.
- `cgw_branch_is_protected <branch> [--policy <guarded|cleanup|push>]` — pure predicate querying whether `<branch>` is protected under a named policy:
  - `guarded` (default): `${CGW_SOURCE_BRANCH}`, `${CGW_TARGET_BRANCH}`, `${CGW_PROTECTED_BRANCHES}`. Used to guarantee that freeform-message branch globs never exempt policy-guarded branches.
  - `cleanup`: `${CGW_SOURCE_BRANCH}`, `${CGW_TARGET_BRANCH}`, `main`, `master`, `development`, `develop`, `${CGW_PROTECTED_BRANCHES}`. Used by branch cleanup to prevent accidental deletion of active, target, or root default branches.
  - `push`: `${CGW_PROTECTED_BRANCHES}` only. Used by push wrappers to guard against force-pushing shared branches.

**Callers**: `merge_with_validation.sh`, `rebase_safe.sh`, `rollback_merge.sh`, `sync_branches.sh`, `push_validated.sh`, `branch_cleanup.sh`.

---

## non-interactive environment

The deterministic execution environment enforced when `CGW_NON_INTERACTIVE=1` is active (e.g. inside AI agent shells or automated CI runners). Enforces fail-fast discipline on operations that would otherwise block on stdin or terminal UI devices.

**Enforced variables and contracts**:

- `GIT_TERMINAL_PROMPT=0`: Git fails immediately with code 128 rather than blocking on stdin for passwords, tokens, or passphrases.
- `GIT_PAGER=cat`: Prevents Git from launching interactive pagers (`less`, `more`) that stall agent command workers.
- `GIT_EDITOR=:` / `GIT_SEQUENCE_EDITOR=:`: Evaluates to a no-op that accepts auto-generated messages (e.g. clean merges) while cleanly aborting commits with empty or unedited message templates.
- `GIT_OPTIONAL_LOCKS=0`: Suppresses optional stat-cache lock acquisition on read-only inspection commands (`git status`, `git diff-index`, `git rev-parse`), eliminating index lock collisions between concurrent agents and background watchers.

**Implementation seam**: `scripts/git/_config.sh` and `run_git_with_logging` in `scripts/git/_common.sh`.

---

## reflog action provenance

The structured naming pattern stamped into Git's native reference logs (`.git/logs/HEAD` and `.git/logs/refs/heads/*`) via the `GIT_REFLOG_ACTION` environment variable during automated wrapper execution.

**Format**: `${CGW_REFLOG_PREFIX:-cgw}: <script_basename>` (e.g. `cgw: commit_enhanced`, `cgw: merge_with_validation`, `cgw: rollback_merge`, `cgw: undo_last`).

**Implementation seam**:

- `cgw_set_reflog_action <action>` in `scripts/git/_common.sh`.
- Stamped by all mutating scripts (`commit_enhanced.sh`, `merge_with_validation.sh`, `rebase_safe.sh`, `cherry_pick_commits.sh`, `rollback_merge.sh`, `undo_last.sh`).
- Recognized and queried by `recover.sh reflog --cgw-only` (via `git reflog --grep-reflog="^cgw:"`) and `undo_last.sh commit` provenance inspection.
