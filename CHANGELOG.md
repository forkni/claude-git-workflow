# Changelog

## v0.30.0 (2027-01-01)

> Changes since `v0.29.1`

### New Features

- **`create_pr.sh` and `merge_pr.sh` name the next steps**: for a created PR and after a completed merge, the last line is now `NEXT: (1) <step> (2) <step> ...`. After a new PR, it names the CI gate and a review. After a merge, it names the CI gate, the sync of the base branch and the clean-up of the PR's own branch or worktree. Each command works as printed from the folder that the script was called from, also a subfolder or a linked worktree without `scripts/git`. The clean-up commands only preview: add `--execute` after the last argument to apply them. A step that does not apply is left out, and there is no line after a dry run, a failure or a merge that is still pending. The scripts run none of the steps. SKILL.md tells the agent to run the CI gate itself and to offer the other steps to the user as one question.
- **New setting `CGW_NEXT_AFTER_MERGE`**: a step that only one repo needs after a merge, such as `deploy: ./deploy.sh`. `merge_pr.sh` prints it as the last step of its `NEXT:` line. The default is empty.
- **`branch_cleanup.sh --branch <name>` takes one branch**: of the merged local branches, it deletes only this one. Without the option it takes all of them, as before. When the branch is not merged, is protected or is checked out, it deletes nothing and exits `0`.
- **`verify_ci.sh` prints why the failed jobs failed**: after the `CI: red` lines, a red verdict now has `CI: note <job>[, <job>]: <message>` lines with the failure annotations of the failed GitHub Actions jobs, if they have any. A job that GitHub never started, for example because of a spending limit, has no log, so this is where its reason shows. At most 20 failed jobs are read and 10 messages printed, 300 characters each. The exit codes do not change, and a failed read of the annotations leaves the verdict as it is. SKILL.md tells the agent to read these lines first, and to stop and report to the user, with no fix loop, when a job did not start because of payments or a spending limit.

### Behaviour changes

- **`branch_cleanup.sh --execute` exits `1` when a branch cannot be deleted**: before, it printed `[FAIL]` and exited `0`.
- **The clean-up never deletes `development` or `develop`**: with no `CGW_SOURCE_BRANCH` set, `branch_cleanup.sh --execute` deleted a local `development` that was merged into the target. Both names are now protected like `main` and `master`.
- **The guardrail names the clean-up of one branch**: the message that blocks `git branch -D` named `branch_cleanup.sh --execute`, which deletes every merged local branch. It now names `--branch <name> --execute`.

### Fixes

- **`branch_cleanup.sh` deletes each branch that it lists**: it used `git branch -d`, which refuses a branch that is merged into the target but not into the current branch. It now checks the merge into the target itself. A tag with the name of the target branch no longer makes other branches look merged.
- **`sync_downstream.sh` finds its temporary path in every Windows spelling**: the script refuses to push a sync commit that records its temporary worktree path. When `TEMP` was a short (8.3) path, such as `C:/Users/RUNNER~1/...`, it did not recognise the path that `configure.sh` had written, and pushed the commit with exit `0`. It now looks for the random name of the temporary folder, which is in every spelling.
- **`verify_ci.sh --pr` keeps the URL of a red check from another app**: for a check that does not come from GitHub Actions, the `CI: red` line had no URL.

## v0.29.1 (2026-12-23)

> Changes since `v0.29.0`

### Behaviour changes

- **`/auto-git-workflow-cmd` sets `effort: medium`**: the command's frontmatter now sets the effort level. The level applies from the load of the menu to the end of that turn. An action that you pick from the menu in a later turn runs at the session's level.

## v0.29.0 (2026-12-14)

> Changes since `v0.28.0`

### New Features

- **`push_validated.sh` refuses a branch whose PR is merged or closed**: a push to a branch whose PR is already merged adds commits that no PR will merge. On 2026-12-13 a HyprZero lane pushed a review fix to a branch 20 minutes after its PR was merged, and a second PR was needed. Before the push, the script now runs `gh pr list --head <branch> --state all` in the `CGW_REMOTE`, `origin` and `upstream` repos (a fork's PR lives upstream) and keeps the PRs whose head is the `CGW_REMOTE` repo. When none is open and the newest is merged or closed, it exits `1` with `PR <n> was merged at <time>: push to a new branch from <base> and open a new PR`. An open PR or no PR pushes as before, and the lookup stops at the first open PR. If `gh` is missing or fails, the script prints one warning and pushes. The check is skipped for long-lived branches (source, target, default, protected) and for a remote that is not on github.com. `--allow-closed-pr` skips it; `--dry-run` reports the refusal and exits `1`.
- **A message-only change through `commit_enhanced.sh`**: an `amend!` subject with nothing to commit stopped with "No changes to commit", so the only way to change a commit's message alone was a raw `git commit --amend`. Now, when the run selects no content (no `--only`, nothing staged, and a clean tree or `--staged-only`), the wrapper makes an empty `amend!` commit with `--allow-empty`, and `rebase_safe.sh --autosquash` folds it as a message-only change. The body with the new message is still required. A run that selects paths, or whose only staged file is local-only, still fails when nothing is left to commit, and every other subject with nothing to commit stops as before. The skill's "Autosquash subjects" paragraph, `wrapper-recipes.md` and `--help` show the recipe.

### Behaviour changes

- **The default `CGW_NET_TIMEOUT` is 600 s (was 120 s)**: a push's time includes the remote's pre-push hook. In a repo whose hook runs its test suite (about 4.5 minutes), every `push_validated.sh` run ended in `git push timed out after 120s` (exit `124`) although the hook passed. 600 s still ends a hung remote; `0` still means no limit, and a value in `.cgw.conf` still wins.

### Fixes

- **Timeout messages name the limit used**: `cgw_remote_reachable` and `cgw_remote_branch_exists` printed the raw `CGW_NET_TIMEOUT` value, while `cgw_net_git` falls back to the default for a value that is not a whole number. With `CGW_NET_TIMEOUT=10m` the message said "timed out after 10ms" although the limit was 600 s.

### Docs

- **`push_validated.sh --force` help text**: it read "explicit --force-with-lease=<ref>:<sha>", which reads as if the script takes that flag (passing it gives "Unknown flag"). The header comment, `--help` and `script-reference.md` now say that plain `--force` fetches the remote branch and pushes with `--force-with-lease=refs/heads/<branch>:<fetched sha>`, or an empty lease when the branch is not on the remote yet.

## v0.28.0 (2026-12-07)

> Changes since `v0.27.0`

### New Features

- **`sync_downstream.sh` pushes a release to the repos that vendor CGW**: a repo that tracks copies of the CGW skill, command or hooks (such as a dotfiles repo) got a release only when someone ran `sync_cgw_tooling.sh` there by hand. Run in the claude-git-workflow checkout, the new script syncs each repo in the new `CGW_SYNC_TARGETS` setting (space-separated paths) or given as arguments. For each repo it makes a worktree off the repo's default branch and runs `sync_cgw_tooling.sh` there from a clean export of `--ref` (default `HEAD`), so the working tree of the CGW checkout does not reach the copies, and none of its `CGW_*` settings do either. It then pushes `chore/sync-cgw-<tag or short sha>` with the repo's own `push_validated.sh`, removes the worktree, and prints a PR text draft and the `create_pr.sh` command. It never opens the PR. It skips a path missing on this machine (so one value can list the clone on each machine), a second path with the same origin URL, and a branch already on origin; a repo already current gets no branch. It refuses to push a sync commit that records its temporary worktree path, which happens when a repo tracks `.agents/hooks.json`. Exit `0` every repo synced, current or skipped; `1` a repo failed, with its worktree kept; `2` usage error.
- **`create_release.sh --push` runs the downstream sync**: when `CGW_SYNC_TARGETS` is set, the pushed tag is followed by `sync_downstream.sh --ref <version>`. A failed sync exits `3` (not `1`, so a caller does not retry the release) and says the tag is pushed and how to rerun the sync. `--no-sync` skips it; without `--push`, the next-step lines name the sync command.

### Behaviour changes

- **Every script refuses to run with older libraries**: a half-applied tooling update can pair a new script with an older `_common.sh` or `_lib_*.sh`. A function that is missing exits `127`, and a check that calls it reads that as a plain "no", so the script went on with the check skipped. v0.27.0 added a `_NEEDS` list to `merge_pr.sh`, `verify_ci.sh` and the pre-commit and pre-push hooks. Now every entry script in `scripts/git/` that calls a library function has one, and so does `hooks/pre-rebase`. A script whose list names a missing function prints `[ERROR] <dir> libraries do not match <script>: no <function>. Update scripts/git.` and exits `1`. `repo_state.sh` reports it as `error=tooling-mismatch` (exit `1`). `configure.sh` used to check only `cgw_confirm`. `sync_cgw_tooling.sh` has no list, because it is the step that replaces the older libraries.
- **The refusal names the repair command**: every script's message ends with `Update scripts/git: ./scripts/git/sync_cgw_tooling.sh --from <CGW checkout>`, and `verify_ci.sh` adds it to its `CI: unverified` line. The hooks print the path of the libraries they loaded (`${CGW_HOME}/scripts/git/sync_cgw_tooling.sh`, which is the main worktree's copy when a linked worktree has none) next to `--no-verify`.
- **New library functions take the `cgw_` prefix**: the guard covers `cgw_*` names; the 15 older helpers without the prefix (`err`, `init_logging`, `ensure_no_stale_index_lock` and others) have shipped since v0.3.2, so every supported library has them, and `tests/unit/needs_lists.bats` freezes that list (it finds `name()` and `function name` declarations): a new library function must take the `cgw_` prefix.
- **The pre-push autosquash refusal says how to publish old history**: the check refuses a `fixup!`, `squash!` or `amend!` commit on a protected branch and skips what a protected remote branch already has. When the remote pushed to has no protected branch yet, there is nothing to skip, so the first push checks the whole history; an old autosquash commit there blocks it. That stays: skipping what other remote branches hold would let a fixup pushed to a feature branch reach `main` unchecked. The refusal now says `<remote> has no protected branch yet, so the whole history was checked`, and that an old commit can only be published with `--no-verify`.
- **`sync_branches.sh` exits `1` when local changes do not restore cleanly**: after the sync it pops the auto-stash. When that pop conflicted, or git refused it, the script printed a `[!]` line and still exited `0`, so a caller read the sync as done with the work half restored. It now ends with `[WARN] SYNC DONE -- LOCAL CHANGES NOT RESTORED CLEANLY` and exits `1`; the stash is kept. `--help` lists the exit codes.
- **`stash_work.sh drop` needs the stash name in a non-interactive run**: with no name and no terminal, the prompt read nothing and the script printed `Cancelled` with exit `0`. It now lists the stashes and exits `1` with `[ERROR] drop needs the stash name in a non-interactive run, e.g. drop 'stash@{0}'`. It never picks a stash itself.
- **The auto-git-workflow command prints the PR text before it asks**: `command/auto-git-workflow-cmd.md`, `full-promotion.md` (step 4B) and `wrapper-recipes.md` ("Creating a PR") now say to print the full title and body and get the user's approval of that text before `create_pr.sh`. An approval asked for before the text was shown does not count.

### Docs

- `script-reference.md` (twice) and the `verify_ci.sh` header still said `CGW_CI_REQUIRED_WORKFLOWS` limits what is judged. That holds for `--branch` only; `--pr` judges every check on the PR, as `ci-verification.md` and `--help` say.

### Tests

- **The fast batch runs as three CI jobs**: one `fast` job took about 4 minutes, the longest wait on a PR. `tests/run.sh` reads `CGW_TEST_SHARD=k/n` and keeps shard k of n of the selected files: largest `@test` count first, each file goes to the shard with the fewest tests so far, so the split is the same on every run. `branch-protection.yml` runs the fast batch as shards `1/3`, `2/3` and `3/3`. `tests/check_runtime_skips.sh --partial` checks a shard: a listed test that is not in its output is in another shard and is not flagged.
- **Run-time skips are checked on CI**: a test that skips when a tool is missing (`command -v ruff || skip`) passed without running, and `check_skipped_bats.sh` sees only unconditional skips. The `core` and `fast` jobs in `branch-protection.yml` now tee their TAP output into `tests/check_runtime_skips.sh`, which compares the `# skip` lines with `tests/runtime_skips/<batch>.txt` (1 test in `core`, 13 in `fast`). A new run-time skip fails the job, and so does a listed test that runs now. `slow-changed` runs a different set of files on each push and is not checked.
- `dogfood.bats`: an installed hook that differs from `hooks/` now names the fix. `install_hooks.sh` copies from the git-ignored `.githooks/`, so the message gives `cp hooks/<hook> .githooks/<hook> && ./scripts/git/install_hooks.sh`.
- The `commit_enhanced_modes.bats` test "waits for a fresh index.lock to clear" failed in 13 of 24 parallel runs: it removed the lock on a 1 s timer, and under load the script took longer than that to reach its lock check, so the wait path never ran. The lock is now removed once the script's log shows the wait began (0 of 48 failures at twice the load). `lock_retry.bats` gets the same change for its one timer-released lock test that checks the wait message.
- `tests/unit/needs_lists.bats` checks every entry script and hook: its `_NEEDS` list names exactly the library functions it calls (less a function marked `# _NEEDS optional:`), and its loop refuses. It replaces the four tests that each checked one file.

## v0.27.0 (2026-12-07)

> Changes since `v0.26.2`

### New Features

- **`CGW_LOG_DIR` sets the log folder**: the scripts always wrote their logs to `logs/` in the project root, so each linked worktree got a `logs/` folder of its own, which then had to be deleted. Set `CGW_LOG_DIR` (environment or `.cgw.conf`) to write the logs to another folder, created if missing. An absolute path is used as written; a relative path is taken from the project root. A linked worktree reads the main worktree's `.cgw.conf`, so one absolute path there serves every worktree. Empty (the default) keeps `logs/` in the project root, as before. A leading `~/` means `$HOME`. With the setting, the log file names get the PID added (`<script>_<timestamp>_<pid>.log`), so two worktrees that share the folder never write the same file; a folder that cannot be made falls back to `logs/` with a `[WARN]`. The new `cgw_log_dir` in `_common.sh` gives the folder.
- **`commit_enhanced.sh` accepts autosquash subjects**: `fixup! <subject>`, `squash! <subject>` and `amend! <subject>` (also nested, as in `fixup! fixup! <subject>`) pass the format check when `<subject>` is valid. Before, the check refused them, so a fixup commit for `rebase_safe.sh --autosquash` had to bypass the wrapper with raw `git commit --fixup`. `fixup! wip: x` and `fixup! add x` are still refused. An `amend!` commit also needs a body that starts with the target's new subject, because autosquash replaces the target's whole message with that body. The subject-length caps measure the text after the first colon, so the markers do not count against them. `undo_last.sh amend-message` and `hooks/pre-push` use the same check.

### Behaviour changes

- **`merge_pr.sh --wait-checks` stops at a time limit**: the watch of pending checks (`gh pr checks --watch`) had no end, so one job that GitHub left in `pending` made the script wait with every other check green. The watch now stops after `CGW_PR_CHECKS_WATCH_SECONDS` (default `1800`), the script reads the checks one more time. If they are green, the merge goes on. If they are still pending, the script names them and exits `1` with no merge; the log keeps that last read. `0` keeps the watch with no limit, and so does a system with no GNU `timeout` (Windows `timeout.exe` is not used). An interactive run passes `--foreground`, so Ctrl-C still stops the watch.
- **`verify_ci.sh --branch` reports a branch that no workflow runs on at once**: after a push to a feature branch of a repo whose workflows run on a pull request and on a push to the main branches only, the gate waited 30 seconds for a run and then printed `CI: unverified -- no run registered`, exit `2`. It now reads the YAML of each workflow file on that branch. When no push to the branch starts a run and the branch is the head of no open PR, it prints `CI: no workflow triggered (no active workflow runs on a push to <branch>)` and exits `3` with no wait. Any doubt keeps the old wait and verdict: a YAML form it does not know, the default branch, a required workflow, an explicit `--sha`, a tag, a failed `gh` call, a fork (its PRs live in the upstream repo), or a workflow that GitHub runs itself other than Dependabot updates and the Copilot reviewer. The new `cgw_workflow_may_run_on_push` in `_lib_remote.sh` reads the trigger.
- **`worktree_manage.sh link` skips a tracked `scripts/git`**: in a repo that tracks `scripts/git` (CGW itself, or a project that vendors the scripts), `add` and `link` printed `[WARN] scripts/git exists as a real directory`, the log section ended `FAILED` and `link` exited `1`, although the worktree has its own copy from the checkout. They now print `[SKIP] scripts/git is tracked in this repo` and succeed when `scripts/git/_common.sh` is tracked. Any other real directory is still refused.
- **`cherry_pick_commits.sh --only` works on a root commit**: the file list of a root commit was empty, so `--only` refused it with `--only matched no files`. On a merge commit, `--only` now refuses with the reason (`is a merge commit`) and says to pick the merged commits one at a time.
- **The time limits work with uutils `timeout`**: Ubuntu 26.04 ships uutils coreutils, which the probe did not accept, so `CGW_NET_TIMEOUT` was silently off there. The probe now accepts GNU and uutils `timeout`, and still rejects Windows `timeout.exe`.
- **Two fail-open paths are closed**: `pre-push` listed no files for a root commit or a merge commit, so a local-only file in the first commit of a repo or an orphan branch, or one that only a merge added, was pushed. A file that a merge takes unchanged from a parent is not checked again: the parent's own commit is checked in the same push, or was checked when it was pushed. `verify_ci.sh` read a failed `gh workflow list` as "no active workflow" and printed `CI: no workflow triggered` (exit `3`); it now prints `CI: unverified` (exit `2`).
- **The hooks, `verify_ci.sh` and `merge_pr.sh` refuse libraries that do not match them**: all worktrees share the installed hooks, but each one can load its own `scripts/git` libraries, so a half-applied tooling update paired a new hook with old functions. Bash ran on past the `command not found`, and `pre-push` printed `all checks passed` for commits that it must block. `pre-commit` and `pre-push` now stop when a function that they call is missing. `verify_ci.sh` prints `CI: unverified` (exit `2`) in that case, not `not applicable`; when only the push-trigger reader is missing, it keeps its registration wait.
- **`hooks/pre-push` refuses an autosquash commit on a guarded branch**: a `fixup!`, `squash!` or `amend!` commit pushed to the source, target or a protected branch is refused, with the `rebase_safe.sh --squash-last <N> --autosquash --non-interactive` remedy. On any other branch it is pushed. Before this release, the hook refused these commits on every branch as non-conventional.

### Bug Fixes

- **`verify_ci.sh --pr` no longer reports a false green**: it judged the first set of checks that appeared. A workflow that finished in seconds (docs validation) gave `CI: green` before the test workflow had registered any check (seen on PR #120). PR mode now waits, as branch mode does, until the set of checks is unchanged for 10 seconds (60 at most). It also waits for each workflow in `CGW_CI_REQUIRED_WORKFLOWS`, and prints `CI: unverified` (exit `2`) when one never registers. Before, PR mode ignored that setting. PR mode still judges every check, so a failed check outside the list is red. While it waits, a push to the PR or checks that disappear give `CI: unverified` (exit `2`), never a verdict for the old head.

## v0.26.2 (2026-11-28)

> Changes since `v0.26.1`

### Bug Fixes

- **`merge_with_validation.sh` no longer commits a merge that a `pre-merge-commit` hook refused**: when the hook refused, the script reported "Merge conflicts detected" and then made the merge commit itself with `git commit --no-edit`. `git commit` does not run `pre-merge-commit`, so the hook was overridden, the target branch moved and the output said `[OK] MERGE SUCCESSFUL`. A merge that stops with no conflict is now aborted and reported as `[FAIL] MERGE REFUSED`, exit `1`, and the exit trap gives abort-only advice.
- **`stash_work.sh pop` no longer advises `git stash drop` after a refused pop**: when a local change or an untracked file blocked the pop, nothing was applied and the stash was the only copy of the work, but the advice was "Resolve conflicts, then: `git stash drop`". A refused pop now says the stash was not applied and is still saved. A pop that stopped part-way (a `-u` stash whose untracked file already exists) is reported as partly applied, with the command that restores the rest. Real conflicts keep the old advice.
- **A git refusal is no longer reported as a conflict**: `rebase_safe.sh` printed `REBASE HIT CONFLICTS` and `--continue` advice when a `pre-rebase` hook refused, and kept an `--autostash` stashed. `cherry_pick_commits.sh` called an untracked file in the way "already applied?" or "hit conflicts", and `sync_branches.sh` called a refused auto-stash pop "restored with conflicts". Each script now prints a refusal as a refusal (`REBASE DID NOT START`, `CHERRY-PICK REFUSED`, "NOT restored") and gives the auto-stash back. The new `cgw_stopped_on_conflicts` decides this from unmerged index entries and rerere's `MERGE_RR`, so `UA` conflicts, `AD` paths and conflicts that rerere resolved are classified correctly.
- **`rebase_safe.sh --squash-last` reports a paused rebase**: an `edit` or `break` step made `git rebase -i` exit `0` with the rebase still in progress, and the script printed `SQUASH COMPLETE` and popped the auto-stash into it. It now prints `INTERACTIVE REBASE PAUSED` and keeps the stash. Every path that keeps the auto-stash says where the changes are.
- **`cgw_confirm` names the prompt when stdin runs out**: with `CGW_NON_INTERACTIVE=0` and too few piped answers, `[WARN] no answer on stdin (not a terminal) -- treated as no` did not say which prompt got no answer, and `read -p` prints no prompt without a terminal. The warning now ends with `(<prompt>)`.
- **`verify_ci.sh --pr` waits for checks to register**: right after a push, `gh pr checks` fails with "no checks reported on the '<branch>' branch", even with `--json`. The script treated that as a failed query and printed `CI: unverified` within seconds, so the appear-wait (`CGW_PR_CHECKS_APPEAR_SECONDS`) never ran. That one error now means "no checks yet". The test mock for `gh` now fails the same way.
- **`configure.sh` retires the Antigravity shell guardrail when the Python git guardrail is active**: on a machine where `~/.claude/tools/git_guardrail.py` serves Antigravity through `~/.gemini/config/hooks.json`, each `sync_cgw_tooling.sh` run put the project's `.agents/hooks.json`, adapter, `.cmd` runner and `_guardrail_core.sh` back. The Antigravity guardrail is now retired as the Claude Code one is when the `git-guardrail` mod is active. The global registration must name the script under `.claude/tools/`, and an empty project `hooks.json` is removed in local mode only.
- **A git-tracked guardrail install is never retired (ADR-0009)**: a retire depends on one machine, but `sync_cgw_tooling.sh` commits every changed path, and `.agents/` is not local-only. In a project that tracks its install, one sync on such a machine removed the guardrail for every teammate. When any part of an install is tracked, `configure.sh` now keeps the whole install, lists the tracked paths and keeps it current. The setup summary says "superseded" only for an install that was retired.

### Documentation

- ADR-0009 records the retire rule. `CONTEXT.md` defines **superseded guardrail** and **retire**.

## v0.26.1 (2026-11-27)

> Changes since `v0.26.0`

### Bug Fixes

- **`cgw_confirm` reports a piped answer that it ignores**: with no terminal on stdin, `_config.sh` sets `CGW_NON_INTERACTIVE=1` (ADR-0008), so `printf 'no\n' | rollback_merge.sh` took the `accept` policy and never read the `no`. Nothing said so. When the no-TTY rule set the flag and stdin is a pipe or a file, each `accept` or `deny` prompt now prints `[INFO] stdin is not a terminal: piped answer ignored, proceeding|declined (<prompt>) -- set CGW_NON_INTERACTIVE=0 to answer from stdin` on stderr. Nothing is printed for agent shells (stdin on `/dev/null`), for `CGW_NON_INTERACTIVE=1` in the environment, for an explicit `--non-interactive`/`--yes`/`-y` flag (every flag parser now calls the new `cgw_set_non_interactive`, and a test keeps it that way), or for `commit_enhanced.sh --body-file -`. ADR-0008 and the `--help` of the prompting scripts name `CGW_NON_INTERACTIVE=0`. In `stash_work.sh`, piped answers were already ignored before v0.26.0.
- **A commit message that starts with a blank line passes the subject checks**: `cgw_validate_commit_message` and `cgw_commit_subject_length` took the text before the first newline, so `$'\nfix: a'` got an empty subject. It was rejected, and the length caps measured 0. Git drops leading blank lines, so the stored subject was valid. The new `cgw_commit_subject` drops leading lines that hold only whitespace first, and trims trailing whitespace (a CR included) from the subject, as git does. `commit_enhanced.sh` treats a whitespace-only subject given with `--body` as no subject and exits `1`, so the first body line cannot become the subject.

## v0.26.0 (2026-11-26)

> Changes since `v0.25.0`

### Bug Fixes

- **`create_release.sh` makes the tag when stdin is not a TTY**: the script set `CGW_NON_INTERACTIVE=1` only from `--non-interactive`. With no TTY and no flag, `cgw_confirm` read EOF and denied the prompt, so the script printed "Cancelled", exited `0` and made no tag (seen in the v0.25.0 release run from an agent). A prompt that is denied prints `[ERROR] Cancelled: no tag created` and exits `1`, so a caller can see that no tag was made.
- **No TTY means non-interactive in every script, resolved once in `_config.sh` (ADR-0008)**: each script set `CGW_NON_INTERACTIVE=1` from its own `[[ ! -t 0 ]]` check, and 13 scripts had no check. In those, every prompt reached without a terminal read EOF and returned "no", whatever non-interactive policy the call site declared. `rollback_merge.sh`, `rebase_safe.sh`, `cherry_pick_commits.sh`, `branch_cleanup.sh --execute`, `recover.sh`, `bisect_helper.sh`, `merge_docs.sh` and the auto-stash in `_common.sh` did nothing silently, and `rollback_merge.sh` showed its option menu to a closed stdin. `_config.sh` now sets `CGW_NON_INTERACTIVE=1` when stdin is not a terminal, unless the environment sets a value. The per-script checks are gone, and a test fails if one comes back. Agent runs now get the non-interactive git environment of ADR-0007 (`GIT_EDITOR=:`, `GIT_TERMINAL_PROMPT=0`) in every script. With no terminal, `accept` prompts proceed, including destructive ones, and their other guards (`--execute`, a validated rollback target) still apply. `CGW_NON_INTERACTIVE=0` in the environment forces prompts. A forced prompt that reads EOF now prints `[WARN] no answer on stdin (not a terminal) -- treated as no` instead of failing silently or taking its default. `worktree_manage.sh remove` and `remove-merged` no longer refuse without a terminal: they follow their `accept` policy like every other prompt.
- **`verify_ci.sh --sha` takes a short SHA, a tag or `HEAD`, and a usage error exits `4`**: `--sha fb8dbbd` was refused as "not 40-hex" with exit `1`, the same code as "CI red". A caller that dropped stderr (as `/auto-git-workflow-cmd` allows) saw a red verdict while CI was still running. A full 40-hex SHA is still taken as-is. Any other value is resolved with `git rev-parse` and must be a local commit. Every usage error now exits `4` and prints `CI: usage error -- <reason>` on stdout, and `gh` is not called. `ci-verification.md`, `SKILL.md`, `script-reference.md`, `full-promotion.md`, `README.md`, `CLAUDE.md` and the docs list the new exit code.

## v0.25.0 (2026-11-26)

> Changes since `v0.24.0`

### New Features

- **`create_pr.sh --base-remote <name>` opens a cross-repo PR (fork → upstream)**: the script used one remote, `CGW_REMOTE`, for every role of a PR: the repo that receives it (`--repo`), a bare `--head`, both branch checks and the commit range. A fork could not open a PR into its upstream: `CGW_REMOTE=upstream` failed the source-branch check, and `CGW_REMOTE=origin` opened the PR inside the fork. Agents then used raw `gh pr create`. `--base-remote` names the remote of the repo that receives the PR, and `CGW_REMOTE` stays the remote of the source branch. When the two remotes resolve to different repos, the script passes `--head <fork-owner>:<branch>`, checks the target branch on the base remote, allows the same branch name on both sides and prints a `CI gate:` line that runs `verify_ci.sh` against the upstream repo. An unknown base remote, a fork owner that does not resolve, or a fork with the same owner as its upstream exits `1` before `gh` runs. An upstream remote whose push URL is disabled (`git remote set-url --push upstream no_push`) resolves from its fetch URL, in `create_pr.sh` and in `verify_ci.sh`. There is no config variable, because one fork opens PRs both into itself and into its upstream (PR #100).
- **`commit_enhanced.sh --body <text>` and `--body-file <path>` add a commit message body**: the positional argument is the subject. The wrapper had no flag for a body, and an agent that must end each commit with a `Co-Authored-By:` trailer could not do that through the wrapper. In a project whose guardrail blocks raw `git commit`, those commits lost the trailer. `--body` adds one paragraph and can repeat. `--body-file` adds the text of a file, and `-` reads stdin. The two mix in the order given, with one blank line between paragraphs. The body keeps its line breaks, so a last paragraph of trailer lines stays a git trailer block. The conventional-format check and the 50/72 length caps read the subject line only. `CGW_FREEFORM_MESSAGE_CHECK` gets the whole message, the same as a `commit-msg` hook. A missing or empty body, a `--body` value that starts with `--`, and a body with no subject (outside a merge, checked before the staging and lint steps) exit `1`. During a merge, the body follows git's prepared merge message. `--body-file -` exits `1` in an interactive run, where the prompts need stdin, and when it is given twice. A CRLF body file is read as LF. A subject-only call commits the subject alone, as before (PR #101).

### Bug Fixes

- **A lock released during the `index.lock` check counts as cleared**: `ensure_no_stale_index_lock` in `_lib_lock.sh` ran `stat` on a lock that another git process had just removed. After the fast-path check, this returned `1` ("Could not stat"), so `cgw_run_with_lock_retry` gave up without running git. After the wait for a fresh lock, it reported "Lock still present ... Stopping" for a lock that was gone. A missing lock now returns `0`. A lock that is present but cannot be read still returns `1`.
- **`sync_cgw_tooling.sh` refreshes a tracked `cgw.conf.example`**: the sync updated scripts, hooks and guardrails but left `cgw.conf.example` stale. It now copies the file from the CGW source when both copies exist and differ.
- **`configure.sh` registers the agy guardrail again when the registered path does not resolve**: a tracked `.agents/hooks.json` from another machine or drive (for example `F:/...` on a `D:/` checkout) named a script that does not exist here, and the installer reported the guardrail as already registered. It now checks that the registered command is a file before it skips registration.
- **A subject over the hard cap prints an `[ERROR]` in non-interactive mode**: an 84-character subject stopped the commit with exit `1`, a reason on stdout and only the generic `cgw_confirm` abort line on stderr ("requires confirmation ... run the command in your own terminal"). Agents read this as a stop with no error. The wrapper now writes `[ERROR] No commit made: the subject after the prefix is N chars, over the 72-char hard cap` to stderr and the log, with the fix (`--body`, or `CGW_ENFORCE_SUBJECT_LENGTH=0`) (PR #101).
- **`cgw_validate_commit_message` reads the subject line only**: `grep` over the whole message accepted `Add a thing` as a subject when a body line started with `fix:` (PR #101).

### Documentation

- `skill/SKILL.md`, `skill/references/wrapper-recipes.md`, `skill/references/script-reference.md` and `skill/references/ci-verification.md` describe `--base-remote`. `ci-verification.md` runs the upstream CI gate one time: exit `2` or `3` (a maintainer must approve fork workflows, or the upstream has none) is reported, not retried. `CONTEXT.md` defines **head remote**, **base remote** and **cross-repo PR**.
- `skill/SKILL.md`, `skill/references/script-reference.md`, `skill/references/wrapper-recipes.md`, `docs/usage.md` and `README.md` describe `--body` and `--body-file` (PR #101).

### Tests

- `tests/integration/commit_enhanced_body.bats` (21 tests) and a `tests/unit/common.bats` test cover the body options, the stdin and CRLF cases, the trailer, the `[ERROR]` line and the subject-only format check (PR #101).

## v0.24.0 (2026-11-21)

> Changes since `v0.23.3`

### New Features

- **`branch_switch.sh [-c] <branch> [<base>]`**: creates a branch or switches branches in the current worktree through `git switch`. No wrapper did this before: `worktree_manage.sh add` makes a branch only in a new worktree, and `pr_checkout.sh` only checks out PRs, so a session with uncommitted changes fell back to a raw `git switch -c`. `-c` creates the branch at `<base>` (default HEAD) with no upstream, unless `<base>` is `<remote>/<branch>` itself. Without `-c`, a local branch is switched to, and a branch that exists only on the remote becomes a local tracking branch. Uncommitted changes are listed and carried over. The script never passes `--force`, `--discard-changes` or `--merge`: when git would overwrite a change it exits `1` and points to `stash_work.sh push`. It also refuses during a merge, rebase, cherry-pick, revert or bisect, for a branch that another worktree has checked out, and for an existing or invalid branch name (`HEAD` included). It warns about skip-worktree and assume-unchanged paths among the carried changes. `-c` works from a detached HEAD, so it saves detached commits. `--dry-run` prints the `git switch` command. Every exit writes a `Result` line to the log. The installers and `sync_cgw_tooling.sh` copy `scripts/git/*.sh`, so a project gets it with its next update.

### Documentation

- `README.md`, `docs/usage.md`, `skill/SKILL.md`, `skill/references/wrapper-recipes.md`, `skill/references/script-reference.md` and `command/auto-git-workflow-cmd.md` describe `branch_switch.sh`. The `README.md` script and module counts now match the lists (34 scripts, 6 core modules).

### Tests

- `tests/integration/branch_switch.bats` (23 tests) and the `help_flags.bats` entries cover the new script. `skill/evals/auto-git-workflow-benchmark.json` gains `branchswitch-001-create-dirty-tree`, which fails an agent that runs raw `git switch` or `git checkout -b`.

## v0.23.3 (2026-11-15)

> Changes since `v0.23.2`

### Bug Fixes

- **`commit_enhanced.sh` accepts the commit types `build`, `ci` and `revert`**: the built-in list stopped at `perf`, so `ci(lint): ...` was refused in a project whose branches use the prefix `ci/`. The three types complete the Conventional Commits set. The commit-message check, the pre-push hook, the help texts, `cgw.conf.example`, `docs/usage.md` and the skill table list them. A project that already put one of them in `CGW_EXTRA_PREFIXES` keeps working
- **`merge_pr.sh --delete-branch` also deletes the local head branch**: it removed only the remote branch. GitHub merges remotely, so the local base branch stays behind and `git branch -d` then refused the local head branch. The script now deletes the local branch when its tip is part of the merge commit. It keeps the branch, prints a `[WARN]` and leaves the exit status unchanged when the branch is protected (the source branch, the target branch or an entry of `CGW_PROTECTED_BRANCHES`), the PR comes from a fork, the branch has commits the merge commit lacks, a worktree has it checked out, or the merge commit is not available locally. `--dry-run` announces the local delete

## v0.23.2 (2026-11-13)

> Changes since `v0.23.1`. No change in the shipped scripts: the only edit is the `description` line of the skill.

### Documentation

- **The skill description is 478 characters, down from 802**: the `description` of `skill/SKILL.md` is in the system prompt of every turn in a project that installs the skill. It no longer lists the 18 wrapper scripts by name. Those names are in the skill body, which loads when the skill triggers. The text now covers each git operation other than read-only status, log, diff and show, and it names the operations, bisect and changelog included. It keeps the four guarantees (lint validation, local-only file protection, backup tags, force-push guards). A project gets the new text with `sync_cgw_tooling.sh --from <checkout>`.

## v0.23.1 (2026-11-11)

> Changes since `v0.23.0`

### Bug Fixes

- **The installer no longer reports a CRLF checkout of the current hook as customised**: in a project with `core.autocrlf=true` and no line-ending rule for `.githooks/`, git checks the LF hook templates out with CRLF, and every `configure.sh` / `cgw-batch-install.cmd` run printed `[!] It differs from the current CGW template` and kept the hook. `configure.sh` now compares hooks with the new `cgw_same_text_ignoring_cr` in `_common.sh`, reports such a hook `already up to date` and leaves the file as git wrote it. The `.git/hooks` backup checks in `configure.sh` and `install_hooks.sh` use the same compare, so a line-ending difference makes no `.bak`.
- **The stale-stock hook lookup finds versions made by a merge commit**: `_hook_stock_version` ran `git log --find-object` without `-m`, which skips merge diffs. The current `hooks/pre-commit` exists only as the merge result of PR #76, so the lookup did not know it, and any stock version that only a merge produced was kept as a customisation. The lookup now passes `-m`. Two tests in `tests/integration/hook_preservation.bats` (PR #91).

## v0.23.0 (2026-11-11)

> Changes since `v0.22.2`

### Behaviour changes

- **`worktree_manage.sh remove --execute` exits 1 when the folder stays**: when git deletes a worktree's files and its registration but cannot delete the folder (on Windows, a process uses it as its working folder), v0.22.0 printed `[OK] Worktree removed` and exited 0. It now prints `[ERROR] Folder still exists: <path>`, says that git no longer registers the worktree and that a process holds the folder, and exits 1. This also applies when git itself exits 0. On Windows the error names the holding process when its command line names the folder (one `Get-CimInstance Win32_Process` call through `powershell.exe`).

### New Features

- **`worktree_manage.sh list --status [--no-pr]`**: one row per linked worktree with the branch (or `detached`), merged into `<remote>/<default branch>` (yes/no), changed files, untracked files, commits ahead and, when `gh` reaches the GitHub remote, the newest PR state (one `gh pr list` call; `--no-pr` skips it). The last column says why `remove-merged` would keep the worktree, and a summary line counts the safe ones. A diverged skip-worktree or assume-unchanged file counts as changed.
- **`worktree_manage.sh remove-merged [--execute] [--non-interactive]`**: dry-run by default. It selects the worktrees that are merged, with 0 changed, 0 untracked and 0 ahead (a detached one when its HEAD is in the default branch). It never selects the main, current or a locked worktree, or a worktree whose folder a process names on its command line. With `--execute` it removes each one through the `remove` code path and deletes its branch with `git branch -d` (never `-D`, never a protected branch). One line per worktree; exit 1 if any selected removal failed. Gitignored files in a selected worktree are deleted without a count, like `remove` (see `docs/usage.md`). 14 new tests in `tests/integration/worktree.bats` (PR #89).
- **pyrefly baseline and a strict typecheck mode**: `cgw_run_typecheck` passes `--baseline=<CGW_TYPECHECK_BASELINE>` (default `.pyrefly-baseline.json`) to pyrefly when the file exists, unless `--baseline` is already in `CGW_TYPECHECK_CHECK_ARGS` or `CGW_TYPECHECK_EXCLUDES`. `CGW_TYPECHECK_REQUIRED=1` makes a configured but missing typechecker a blocking failure instead of a warning. Both keys are in `cgw.conf.example` and `docs/configuration.md`. 4 tests in `tests/integration/check_lint.bats`.

### Documentation

- `docs/usage.md`, `README.md`, `skill/references/script-reference.md` and `skill/references/wrapper-recipes.md` list the new worktree subcommands and their limits.

## v0.22.2 (2026-11-02)

> Changes since `v0.22.1`. No behaviour change in the shipped scripts: the only edits there are comments and `shfmt` layout. The rest is the test suite and CI.

### Bug Fixes

- **A slow Bats file now runs on a pull request when any script it runs changes**: `cc_guardrail.bats` runs `commit_enhanced.sh`, `configure.sh`, `worktree_manage.sh`, `push_validated.sh`, `branch_cleanup.sh` and the agy hook, but none of them selected it, so a PR that broke one skipped the guardrail tests until the monthly run. All five slow files were audited the same way (`merge_pr.bats` also runs `rollback_merge.sh`, `configure.bats` also runs `setup_attributes.sh`). A file trigger must now equal the changed path (a trailing `/` still names a directory), so `configure.sh.bak` selects nothing.

### Maintenance

- **CI runs the core and fast Bats batches on every push; five slow files run monthly**: `tests/run.sh` used to promote `--fast` to the whole suite whenever `CI` was set, so the fast leg ran 1515 tests and the slow leg repeated 541. An explicit mode flag now wins. New `--slow-changed` mode (reads `CGW_CHANGED_FILES`) and `CGW_TEST_LIST=1` (print the selected files). `branch-protection.yml` has `core` / `fast` / `slow-changed` legs; `nightly.yml` is monthly, with `--slow` on Ubuntu and `--all` on Windows. The slow list (`dogfood`, `merge_pr`, `configure`, `cc_guardrail`, `repo_state`) was retuned from CI timings. Ten selection tests in `tests/integration/run_sh.bats`.
- **`commit_enhanced.bats` is split into four files that share one harness**: `commit_enhanced.bats`, `_gates`, `_modes` and `_staged_guard` replace the single file, and the two `index.lock` tests are now deterministic instead of racy. The copies of `setup`, `teardown` and `_run_commit` moved to `tests/integration/_commit_common.bash`, which `staged_checks.bats` also loads (118 tests, none lost or weakened). ShellCheck of the test pass, in CI and in the pre-push gate, now covers `tests/integration/*.bash`.
- **CI pins `shfmt` 3.14.1 to match a current local install**: 3.14.0 changed how a heredoc-bearing `if` line is laid out (mvdan/sh#1047), so the old 3.13.0 pin and a local install disagreed on three hunks in `configure.sh` and `worktree_manage.sh`. Those hunks use the new layout. Two `check_lint.sh` comments now say that the CI shfmt step fails the job through the "Aggregate lint verdict" step.

### Documentation

- **`docs/KNOWN_ISSUES.md` lists the shell style-guide deviations itself** instead of pointing at the git-ignored `CLAUDE.md`. `docs/ci-setup.md` documents the no-base fallback that runs every slow file, and `TESTING_GUIDE.md` records Phases 10 to 12.

## v0.22.1 (2026-11-01)

### Bug Fixes

- **`merge_pr.sh` no longer refuses every PR in a repo whose workflows never run on pull requests**: v0.22.0 refused a PR with no checks whenever the repo had any active workflow, so a repo with only a tag-push release workflow or a scheduled job could merge only with `--skip-checks`. The gate now reads each active workflow's YAML (`gh workflow view --yaml`, new `cgw_workflow_may_run_on_pr` in `_lib_remote.sh`) and refuses only when one mentions `pull_request`. A YAML that cannot be read counts as a pull-request workflow, so the gate still fails closed. When none runs on pull requests, the PR merges with the `treating as no CI` warning. `verify_ci.sh --pr` is unchanged and still reports exit 2 in such a repo.

## v0.22.0 (2026-11-01)

> Changes since `v0.21.0`

### Bug Fixes

- **The pre-push message errors now cover an older bad commit**: `undo_last.sh amend-message` only rewrites the latest commit, so the over-cap and non-conventional errors also name `rebase_safe.sh --squash-last <N>` (interactive; mark the commit `reword`).
- **`merge_pr.sh` no longer merges a PR with no checks when the repo has CI**: after the appear window, "no checks reported" was treated as "no CI" and the PR merged, even if the repo had active workflows that had not registered for the head (or were skipped by path filters). It now asks `gh workflow list` (new `cgw_active_workflows` in `_lib_remote.sh`, shared with `verify_ci.sh`) and refuses with exit 1 when any workflow is active, or when the list cannot be read. A repo with no active workflow still merges with the `treating as no CI` warning.
- **The subject hard cap now applies at all three commit-message gates**: `CGW_COMMIT_SUBJECT_HARD_LEN` (default 72, gated by `CGW_ENFORCE_SUBJECT_LENGTH`) was enforced only by `commit_enhanced.sh`, so `undo_last.sh amend-message` and a direct `git commit` could produce a subject that went out unchecked. `undo_last.sh amend-message` now asks (non-interactive: aborts, commit unchanged) and `hooks/pre-push` refuses to push a commit past the cap, with the fix command in the message. Freeform branches and merge commits stay exempt. With `CGW_ENFORCE_SUBJECT_LENGTH=0` both only warn. The measurement moved to `cgw_commit_subject_length` in `_common.sh`. **A branch that already holds a conventional commit with a subject over the cap now fails its next push** until the commit is reworded (`./scripts/git/undo_last.sh amend-message` for the last one, or `rebase_safe.sh`).
- **`worktree_manage.sh remove` no longer lists the main checkout's untracked files as left in a removed worktree**: when `git worktree remove` deleted a worktree's files but could not delete the directory itself (on Windows, a process holding it open), the wrapper reported a failure and then ran `git -C <path> status` in the empty folder. For a worktree created inside the main checkout, git resolved that to the main checkout and printed its untracked files, which looked like blockers. The wrapper now checks `git worktree list --porcelain` first: when the worktree is no longer registered it prints `[OK] Worktree removed`, names the leftover empty folder for the user to delete, and exits 0. Files are listed only when the path is still a worktree root. Two tests added in `tests/integration/worktree.bats`.

- **`undo_last.sh amend-message` refuses a non-conventional message when non-interactive**: it used to accept one silently, while `commit_enhanced.sh` aborted on the same message, so an agent could amend a commit into a message that `hooks/pre-push` then blocked. It now uses the same `abort` policy: exit 1 with the `non-interactive: ... requires confirmation` message, and the commit is left unchanged. An interactive "no" still prints `Cancelled` and exits 0. One test updated and one added in `tests/integration/undo_last.bats`.

- **`worktree_manage.sh remove --execute` fails loudly with no terminal**: without `--non-interactive`, the confirmation prompt read EOF, printed `Cancelled` and exited 0, so an agent or script took a worktree that was still there for a removed one. With stdin not a terminal and `CGW_NON_INTERACTIVE` unset, it now exits 1 before prompting, names `--non-interactive` and prints the command to rerun. An interactive "no" still prints `Cancelled` and exits 0. The usage error, the post-failure retry hint, the usage examples, the Guardrail's `git worktree remove` deny message and `docs/usage.md` now show `--non-interactive`. Two tests in `tests/integration/worktree.bats`.

## v0.21.0 (2026-10-21)

> Changes since `v0.20.0`

### New Features

- **Untracked-file warning in `commit_enhanced.sh`**: a commit no longer leaves new files out silently. Once the commit's file set is final (`--only` and `--staged-only` honoured), the script prints `[WARN] N untracked file(s) are NOT included in this commit` to stderr, with the first 10 paths and `... and K more`. Files matching `CGW_LOCAL_FILES` (same `cgw_is_local_file` matcher) and CGW's own `logs/` are skipped; the exit code and behaviour are unchanged. `--strict-untracked` / `CGW_STRICT_UNTRACKED=1` turn it into a refusal before anything is committed (non-zero exit; fix with `git add`, `.gitignore` or `CGW_LOCAL_FILES`), and `--no-untracked-check` / `CGW_UNTRACKED_CHECK=0` switch the check off and win over strict. Registry rows in `_config.sh`, documented in `cgw.conf.example` and `docs/configuration.md`, with 14 tests in `tests/integration/commit_enhanced.bats`.
- **`repo_state.sh`: tested repo-state scan for `/auto-git-workflow-cmd`**: the command's Step 1 no longer hand-runs seven git commands and maps them to the suggestion table by eye. `scripts/git/repo_state.sh [--json]` is read-only (no fetch, no log file; ahead/behind uses the remote-tracking refs already on disk) and reports the preconditions (inside a work tree, has commits, detached HEAD), branch, upstream, ahead/behind, staged/unstaged/untracked/conflicted counts, the in-progress operation (merge, rebase, cherry-pick, revert, bisect, also in linked worktrees), stash count, local-only files (`cgw_is_local_file`), the commits not yet on the target, and `suggestion=<1-11>` with `suggestion_label` encoding the command's 11-row table. Output is stable `key=value` lines, or one JSON object with `--json` (built in bash, no `jq`). Exit `0` whenever a report was produced, `1` for not-a-repo or no commits, `2` for a usage error. The table stays in the command as the rule documentation. Documented in `README.md`, `docs/usage.md`, `skill/SKILL.md` and `skill/references/script-reference.md`, with 51 tests in `tests/integration/repo_state.bats` (one per suggestion row, paused merge/rebase/cherry-pick/revert/bisect, detached HEAD, not-a-repo, JSON validity, and a check that status, refs, index and the `.git` tree are untouched).
- **Network timeout (`CGW_NET_TIMEOUT`)**: a hung or unreachable remote no longer hangs a script forever. New `cgw_net_git` in `scripts/git/_common.sh` runs git under GNU `timeout` (default 120 seconds, `0` disables the limit); on exit 124 it names the operation, the limit and the knob, and returns 124. GNU timeout is detected by its `--version` banner, so Windows `timeout.exe` is never mistaken for it, and the helper falls back to plain git when `timeout` is absent or not GNU. `GIT_TERMINAL_PROMPT=0` is set only in non-interactive mode, and interactive runs use `--foreground` so credential prompts keep working. The fetch, ls-remote, remote prune and tag-push sites in `create_pr.sh`, `create_release.sh`, `merge_pr.sh`, `push_validated.sh`, `rebase_safe.sh`, `sync_branches.sh`, `verify_ci.sh` and `branch_cleanup.sh` use it, and `run_git_with_logging` routes `push`, `pull`, `fetch`, `clone` and `ls-remote` through it. `cgw_remote_reachable` and `cgw_remote_branch_exists` re-emit the timeout message, since they discard git's output, and return 124 so a failed probe is not read as "absent". `branch_cleanup.sh` prints a timed-out prune instead of reporting "No stale remote-tracking refs". Registered in `_config.sh`, `cgw.conf.example` and `docs/configuration.md`. 21 unit tests in `tests/unit/net_timeout.bats` and 5 integration tests in `tests/integration/net_timeout.bats`. `verify_ci.sh --timeout` (CI polling) is unchanged.

### Bug Fixes

- **`clean_build.sh --execute` no longer deletes git-tracked files**: a tracked `crash.py`, `Backup/` or `build/` directory matched the cleanup patterns and was removed. Every deletion loop now skips any path git tracks and prints `[SKIP] tracked: <path>`; untracked artifacts are cleaned as before. New `tests/integration/clean_build.bats` and `repo_health.bats`.
- **`git rm` in conflict auto-resolution passes `--`**: `cgw_resolve_safe_conflicts` removed DU (opt-in) and DD conflict paths with an unguarded `git rm "${f}"`, so a path starting with a dash was read as an option. Both calls now use `git rm -- "${f}"`; two regression tests in `tests/unit/common.bats` (a DD path `-f` and a DU path `-f.txt`) fail on the old code.

### Maintenance

- **Mock shims win on Linux (`set +h` in `setup_mock_bin`)**: bash remembers the path of every command it has run, so a shim written into `${MOCK_BIN_DIR}` after the real `git` or `timeout` had already run was ignored on Linux (Windows/MSYS hid this), and the test hit the real binary. `setup_mock_bin` now turns hashing off for the test, which replaces the per-helper `hash -r` calls in `tests/unit/net_timeout.bats` (a `hash -r` under `set +h` exits non-zero, so they are removed). New `tests/unit/mock_bin.bats` fails on Linux without the line.
- **`_common.sh` split into four seam libraries**: `_common.sh` drops from 2,899 to 1,202 lines. The remote/network helpers move to `_lib_remote.sh`, the index-lock helpers to `_lib_lock.sh`, the conflict policy to `_lib_conflict.sh` and the lint pipeline to `_lib_lint.sh`. The function bodies are byte-identical to the old ones. `_common.sh` sources each lib and returns 1 with an error if one is missing; the hooks source it with `|| exit 1`, so they still fail closed (`tests/integration/hook_bootstrap.bats` covers all four libs).
- **Long `main()` functions split into `_step_*` functions**: `commit_enhanced.sh` (768 to 378 lines), `configure.sh` (438 to 231), `check_lint.sh` (403 to 283) and `cherry_pick_commits.sh` (445 to 218). No behaviour change. `merge_pr.sh` and `rollback_merge.sh` stay as they are, with the trigger recorded in `docs/KNOWN_ISSUES.md`.
- **Licensing alignment**: every shipped script, hook and lib carries the SPDX header (`tests/unit/spdx_headers.bats` enforces it), with the MIT holder and README provenance aligned. `docs/progit.pdf` is untracked (still gitignored) and the finished index-lock plan doc is removed; ADR 0007 is the record.

### Documentation

- **`SKILL.md` trimmed from 755 to 336 lines**: the per-operation recipes move to the new `skill/references/wrapper-recipes.md`; the rules, commit format and flag reference stay in `SKILL.md`, so the skill loads less on every git request.
- **Release checklist**: new `skill/references/release-checklist.md` for the work `create_release.sh` leaves to the operator. Before tagging: CI green on the release commit, version bumped, changelog generated, and a rollback plan with its triggers written down. After: `verify_ci.sh --branch vX.Y.Z` passes and a release asset is downloaded and used. Linked from `SKILL.md` (next to the release block and in the reference list), `script-reference.md` and `docs/usage.md`; `tests/verify_skill_commands.sh` now checks its script calls.
- **Secrets and local config**: new `skill/references/secrets-and-local-config.md` (gitignored real config plus a committed `*.example`, no hardcoded keys, rotate anything ever committed, and what `CGW_LOCAL_FILES` protects versus what it does not scan), linked from `SKILL.md` and `removing-sensitive-data.md`. The `commit_enhanced.sh` flag tables in `SKILL.md` and `script-reference.md` list the new flags.
- **Network timeout in the skill**: `skill/references/error-recovery.md` gains a "Remote Hung or Unreachable (exit 124)" section (what the message means, raise or disable `CGW_NET_TIMEOUT`, do not retry in a loop, GNU `timeout` requirement), and the environment-variable table in `script-reference.md` lists `CGW_NET_TIMEOUT`, `CGW_STRICT_UNTRACKED` and `CGW_UNTRACKED_CHECK`.
- **Every setting is named in the skill**: a new test in `tests/unit/config_registry.bats` holds each `cgw_config_registry` row to `skill/`, the surface agents read (until now it checked only `cgw.conf.example` and `docs/configuration.md`). It found six settings the skill never mentioned, now in the `script-reference.md` environment table: `CGW_LOCK_RETRY_ATTEMPTS`, `CGW_LOCK_RETRY_DELAY`, `CGW_PR_CHECKS_POLL_SECONDS`, `CGW_ICASE_PATHSPECS`, `CGW_REFLOG_PREFIX` and `CGW_UV_SYNC_ARGS`.
- **`worktree_manage.sh remove` needs `--non-interactive` from an agent**: `SKILL.md`, `script-reference.md` and `error-recovery.md` showed `remove --execute` alone, which prints `Cancelled` and removes nothing when no one answers the confirmation. The examples now pass `--non-interactive`, and the `worktree-001` benchmark eval expects it.

## v0.20.0 (2026-10-18)

> Changes since `v0.19.1`

### New Features

- **Path-scoped commit gates (`CGW_STAGED_CHECKS`)**: `commit_enhanced.sh` now runs project checks chosen by staged path, one `<glob> [<glob>...] :: <command>` entry per line (e.g. `dev/tests/* td/src/* :: python dev/tests/test_smell_baseline.py`). A command runs from the project root when a staged file matches one of its globs, sees the matching paths in `$CGW_CHECK_FILES`, and blocks the commit on a non-zero exit; a line without ` :: ` fails closed. The gates run in the lint step after the congruence guard, so `--skip-lint` skips them. New `cgw_run_staged_checks` in `scripts/git/_common.sh`, registry row in `_config.sh`, documented in `cgw.conf.example`, `configure.sh`'s generated config, `docs/configuration.md` and `skill/references/script-reference.md`, with 7 tests in `tests/integration/staged_checks.bats`.

### Bug Fixes

- **A quoted `.cgw.conf` value may span lines**: the loader read one line at a time, so the multi-line form of `CGW_STAGED_CHECKS` (one entry per line) loaded as a lone `"`, warned once per entry line, and the gate then failed closed on every commit. The value now runs to the next quote of the same kind, comments and blank lines inside it are kept, an environment variable still wins without a warning, and an unterminated value warns once and is ignored. Tests in `tests/unit/config.bats` and `tests/integration/staged_checks.bats`.

## v0.19.1 (2026-10-17)

> Changes since `v0.19.0`

### CI

- **Pipeline hardening (#48)**: Every job sets `timeout-minutes`. `branch-protection.yml` and `docs-validation.yml` cancel superseded pull-request runs only, so pushes to `development`/`main` always get a verdict, and `release.yml` and `nightly.yml` never cancel. A local composite action, `.github/actions/setup-shell-tools`, installs ShellCheck, shfmt, actionlint and bats-core at pinned versions, each verified by sha256 (bats-core by commit SHA). The lint job now runs `actionlint` and a pinned `zizmor` (exceptions in `.github/zizmor.yml`), shfmt is a blocking check, checkouts set `persist-credentials: false`, and Dependabot has a 7-day cooldown. A `main` ruleset requires `all-gates-green`, with admin bypass. Windows is covered by the weekly nightly only: a trial PR leg took 20+ minutes. Documented in `docs/ci-setup.md`.
- **Link checks**: Dropped the `--exclude-mail` flag current lychee rejects, which had failed the nightly link audit and been hidden in `docs-validation.yml` behind `continue-on-error`. The slash command, whose `../skills/...` links are correct only in the installed layout, is excluded from the lychee runs (#50).

### Bug Fixes

- **`sync_cgw_tooling.sh` keeps ending on a single command line**: shfmt had split the trailing `main "$@"; exit $?` onto two lines, so a sync that replaced the running script could resume at a stale offset. It is one `&&`/`||` list again, which shfmt leaves alone.
- **Windows nightly test failures (#50)**: bats cannot resolve `@test` names holding non-ASCII bytes under the Windows runner's locale, so the em-dash names in `typecheck.bats` and `worktree.bats` were silently dropped; they are ASCII now, and the new `tests/unit/test_names.bats` keeps them so. `cleanup_temp_dir` no longer returns 1 when a `setup()` skip fires before `TEST_TMPDIR` exists, which had failed teardown for every skipped test in `run_tests_gate.bats`.

### Documentation

- The README links Google Antigravity at `antigravity.google` instead of a 404 GitHub URL (#50).

### Style

- `repo_health.sh` and `sync_cgw_tooling.sh` pass `shfmt -i 2 -ci`, and `*.json`, `*.jsonc` and `*.toml` are pinned to LF in `.gitattributes` (whitespace-only renormalization of five JSON files).

## v0.19.0 (2026-10-16)

> Changes since `v0.18.2`

### New Features

- **`--task <id>` flag on `create_pr.sh` (#47)**: Appends `[<id>]` (a tracker ID matching `[A-Za-z][A-Za-z0-9]*-[0-9]+` such as `TZ-123`, or `no-task`) to the PR title after auto-generation, `--title`, and any interactive title prompt. Repeatable with one bracket per ID, skips IDs already present in the title, and rejects malformed values before opening a PR. Documented in `docs/usage.md`, `skill/SKILL.md`, and `skill/references/script-reference.md` with 7 integration tests in `tests/integration/create_pr.bats`.

### Bug Fixes

- **Clear empty-source error in `create_pr.sh` (#46)**: When `CGW_SOURCE_BRANCH` is unset and `--source` is not passed, `create_pr.sh` now stops with the same `No source branch configured. Pass --source <branch>, or set CGW_SOURCE_BRANCH in .cgw.conf.` message used by `validate_branch_pair` (plus a `--source <current-branch>` hint) instead of `Source branch '' does not exist locally`.
- **Count ruff full-format diagnostics in lint error totals (#45)**: Widened `_CGW_DEFAULT_DIAG_REGEX` in `scripts/git/_common.sh` (used by `run_tool_with_logging` and the plain path of `_cgw_run_pipeline_tool`) to match ruff >= 0.5's default indented `--> path:line:col` location line in addition to `^[^:]+:[0-9]+:[0-9]+:`, preventing real ruff findings from being misreported as 0 parsed diagnostics.

## v0.18.2 (2026-10-15)

> Changes since `v0.18.1`

### Bug Fixes

- **Stacked worktrees no longer track their base**: `worktree_manage.sh add <path> <branch> [<base>]` now creates a new branch with `--no-track`, so a branch started from `origin/<base>` (or from any base or HEAD under `branch.autoSetupMerge=always`) has no upstream until its first push instead of silently pointing a bare `git push`/`git pull` at the base's branch. A base that is the branch's own `<remote>/<branch>` still tracks it. Updated `--help`, the header comment, `docs/usage.md` and `skill/references/script-reference.md`.
- **Upstream mismatch hint in `push_validated.sh`**: when an existing upstream differs from the pushed branch, the `upstream left unchanged` notice is followed (after a successful push only) by the `git branch --set-upstream-to=<remote>/<branch>` command that fixes it.

### Testing

- **Reference-doc coverage check**: `tests/verify_skill_commands.sh` now scans `skill/references/script-reference.md`, and a new section fails when a script has no section there or when a flag listed in its `--help` is missing from that section. Section 2 credits a flag only to the script it follows on a line. The check surfaced and fixed missing `configure.sh` flags (`--claude`, `--antigravity`, `--skip-claude`, `--skip-antigravity`, `--skip-agy-skill`, `--skip-agy-guardrail`) and a missing `sync_cgw_tooling.sh` section.

## v0.18.1 (2026-10-15)

> Changes since `v0.18.0`

### Documentation

- **Accurate `branch_cleanup.sh` flag descriptions**: `--execute` deletes merged local branches only (remote-tracking refs are pruned only with `--remote`), and `--older-than <N>` applies to backup tags only, so it does nothing without `--tags`. Corrected in `skill/references/script-reference.md`, `skill/SKILL.md`, and the script's header and `--help` text; added `--execute --remote` and `--tags --older-than` examples. No behavior change.

## v0.18.0 (2026-10-15)

> Changes since `v0.17.0`

### New Features

- **Stacked-PR and local-work guards in `merge_pr.sh` (#44)**: Before merging, `merge_pr.sh` queries open PRs targeting the head branch (`--retarget-all` retargets every stacked PR automatically; `--delete-branch` is refused if any stacked PR is not covered by `--retarget` or if the list cannot be parsed, with CRLF stripped from `gh pr list` output on Windows). Also refuses to merge when a local checkout of the head or base branch has uncommitted changes or unpushed commits (warn-only if `git ls-remote` returns no remote head; override with `--allow-local-changes`).
- **Opt-in explicit staging in `commit_enhanced.sh` (#44)**: Added `CGW_REQUIRE_EXPLICIT_STAGING=1` (default `0`) to refuse non-interactive auto-staging of all tracked modifications unless `--only`, `--staged-only`, or `--all` is passed.

### Refactoring

- **Shared `.local` hook runner (#43)**: Extracted `cgw_run_local_hook` into `scripts/git/_common.sh` (with a guard for an empty main-worktree path) to deduplicate `.githooks/<hook>.local` discovery and linked-worktree fallback across `pre-commit`, `pre-push`, and `pre-rebase`, accompanied by unit and integration tests.

## v0.17.0 (2026-10-15)

> Changes since `v0.16.0`

### New Features

- **Default setup hardening & tooling-copy drift check**: `sync_cgw_tooling.sh` discovers tracked skill and command copies via `git ls-files` and adds a read-only `--check` mode (exits `1` on drift without needing a CGW checkout; `--from` also flags staleness against the source); `setup_attributes.sh` emits `*.example text eol=lf` so example configs no longer show phantom CRLF modifications; `configure.sh` falls back to probing `ruff`/`flake8`/`pylint` when tracked `*.py` files exist without a Python project marker; `cgw_backup_file` retains the plain `.bak` plus the newest 3 timestamped backups; and hooks plus `repo_health.sh` warn when an installed hook differs from `.githooks/<hook>`.
- **CI pipeline security hardening, parallel gates & skip ratchet**: Parallelized `branch-protection.yml` into `validate`, `lint`, and `test` (`fast`/`slow` matrix) gated by `all-gates-green`; pinned all GitHub Actions to full-length commit SHAs (`actions/checkout` v7.0.1, `softprops/action-gh-release` v3.0.3, `crate-ci/typos` v1.51.1, `markdownlint-cli2-action` v24.2.0, `lychee-action` v2.9.0); added `tests/check_skipped_bats.sh` skip-count ratchet, `nightly.yml` cross-platform regression & drift canary workflow, `_typos.toml` spell-check configuration, and `.github/dependabot.yml` targeting `development`.

### Bug Fixes

- **Self-updating `sync_cgw_tooling.sh`**: Allow `sync_cgw_tooling.sh` to update its own copy during sync while keeping `main "$@"; exit $?` on one line so bash never resumes reading at a stale file offset after in-place replacement.
- **Remote-only branch tracking in `worktree_manage.sh add`**: Automatically create a local branch tracking `${CGW_REMOTE}/<branch>` when adding a worktree for a branch that exists only on the remote.
- **Actionable dirty-worktree diagnostic on `worktree_manage.sh remove`**: List blocking modified or untracked files via `git status --porcelain --untracked-files=all` instead of suggesting `--force` (which would discard those files).
- **Linked-worktree `.githooks/*.local` fallback**: `pre-commit`, `pre-push`, and `pre-rebase` hooks now fall back to the main worktree's `.githooks/<hook>.local` when running inside a linked worktree where `.githooks/` is absent.

### Maintenance

- **Remove retired Charlie CI integration**: Removed `.charlie/`, `.agents/daemons/pr-review/`, and Charlie references across docs, skill references, and `create_pr.sh`.

## v0.16.0 (2026-10-11)

> Changes since `v0.15.0`

### New Features

- **`verify_ci.sh`: the post-push CI gate as one command**: `--branch <name>` (or `--pr <N>`, optionally pinned with `--sha`) resolves the pushed commit from the remote (a tag name, annotated or lightweight, resolves to the tagged commit), waits for the GitHub Actions runs it triggered to register and settle, watches them to a terminal state and exits `0` green / `1` red / `2` unverified / `3` not applicable, printing a single `CI:` line on stdout. PR mode binds to the pushed head before reading checks, so a stale previous head can never pass as green. `--timeout`/`--poll` override `CGW_CI_TIMEOUT_SECONDS`/`CGW_CI_POLL_INTERVAL` per call; `CGW_CI_REQUIRED_WORKFLOWS` is now comma-separated and, when set, restricts the verdict to those workflows (all of which must register). The `CGW_CI_*` settings join the config registry; only `CGW_CI_MAX_FIX_ROUNDS` remains agent-facing.

### Documentation

- **CI gate docs point at `verify_ci.sh`**: SKILL.md Rule 6, the command doc, `full-promotion.md` (including the Windows section, whose inline watch one-liners are replaced by the script), `error-recovery.md`, `ci-setup.md`, `usage.md`, `claude-code-integration.md`, `configuration.md`, `cgw.conf.example`, README and CLAUDE.md now describe the one-command gate; `ci-verification.md` keeps the manual `gh` procedure as a fallback.

### Tests & Tooling

- **`verify_ci.bats`**: 32 integration tests over a virtual clock (`CGW_CI_TEST_SLEEP=0`) covering usage errors, the applicability probe, branch and PR mode, registration lag, timeouts, required workflows and the jq filters against a `gh run list` fixture; the `gh` mock gains `run list`, `workflow list` and `pr checks --json` branches.
- **Dogfood tests**: `dogfood.bats` checks that this repo's installed hooks and skill/command copies (Claude Code and Antigravity, the latter after configure.sh's link rewrite) match their sources, and that the pre-push gate below is clean over the files it would check.
- **Pre-push shell-quality gate**: new `scripts/test/run_tests.sh`, the file `hooks/pre-push` already runs as its local test gate, mirrors the three ShellCheck passes of CI's *Shell Script Quality* job (`scripts/git/*.sh`, `hooks/`, `tests/**/*.bats`) over the shell files that differ from the branch's upstream (`--all` for the whole tree; `SKIP_TESTS=1` bypasses it for one push). The tests pass is the one no local check covered before: a literal carriage return in a `.bats` comment reached CI as SC1017.
- **Test runner failure digest**: `tests/run.sh` prints only the `not ok` lines and their diagnostics per failed file plus a `failed: <file>:<n> <name>` summary; `CGW_TEST_VERBOSE=1` restores the full TAP dump, and a failed file whose TAP has no `not ok` line (bats failed before its tests) gets a hint plus its own `failed:` line instead of an empty digest. The doc-snippet linter documents the synopsis convention (usage synopses in `text` fences) and prints a hint on findings.
- **Review follow-ups**: `cgw_pr_view` in `_common.sh` replaces the `_pr_view` copies in `merge_pr.sh` and `verify_ci.sh` (both now CR-stripped); `verify_ci.sh` shares one verdict routine between branch and PR mode and says so when it cannot read the pushed tip to bind a PR head; the pre-push gate reads its changed set in two git calls instead of two per file, and `run_tests_gate.bats` covers that scope selection (unchanged, modified, committed-unpushed, untracked, `--all`, no upstream).

## v0.15.0 (2026-10-11)

> Changes since `v0.14.0`

### New Features

- **`create_pr.sh` `--body` and `--body-file` options**: A caller can now supply the PR body directly at creation instead of following up with `gh pr edit`, allowing Charlie's auto-review to run against the author's written summary rather than the generated commit list. The body is streamed to `gh` on stdin (`--body-file -`), bypassing Windows CLI limits and MSYS path conversion. In addition, `--body-file` resolves relative to the caller's working directory before changing to the project root, and `--dry-run` displays the body.

### Documentation

- **CI gate snapshot verification**: Silenced intermediate output during `gh pr checks --watch` and read a final snapshot upon completion in `references/ci-verification.md`.

### Tests & Tooling

- **Markdown bash snippet linting**: Added Bats static analysis to validate and lint all bash code blocks embedded in skill instructions and command documentation.
- **Test runner progress reporting**: Added per-file progress output from the xargs fallback runner in `tests/run.sh`.
- **Environment isolation**: Isolated `GIT_EDITOR` in non-interactive environment tests.

## v0.14.0 (2026-10-10)

> Changes since `v0.13.2`

### New Features

- **`create_pr.sh` structured output**: Prints the created PR number and pushed head SHA in structured format for downstream callers and automated pipelines.

### Bug Fixes

- **`merge_pr.sh` PR head identity verification**: Ties the checks gate to the PR's verified head commit using `gh pr merge --match-head-commit`, preventing race conditions where checks belonged to a previous head or the head moved during check evaluation.
- **`merge_pr.sh` check polling**: Added `--wait-checks` option to await checks appearance and completion on newly pushed heads, and refuse merging if the PR head lags behind the local branch.
- **PR checks timeout bounding**: Hardened wait loops for PR checks verification with bounded retry timeouts and error handling.

### Documentation

- **CI gate SHA binding**: Documented binding CI verification to the pushed head SHA in `references/ci-verification.md` and related command references.

## v0.13.2 (2026-10-09)

> Changes since `v0.13.1`

### Bug Fixes

- **`undo_last.sh` non-interactive auto-detection**: Inferred non-interactive mode when running without a TTY (`[ ! -t 0 ]`), preventing prompt hangs in non-interactive CI, background tasks, and script runners.
- **Bats test suite assertion integrity**: Resolved all 60 instances of ShellCheck SC2314 (ineffective `! cmd` under `set -e`) across 16 test files by converting them to `run ! <cmd>` or negative output assertions, ensuring test assertions fail immediately on forbidden actions.
- **Multiline regex branch matching in `branch_cleanup.bats`**: Replaced bash multiline regex with line-by-line grep with here-string to reliably detect protected default branches.

### Performance & Test Suite Hardening

- **`check_lint.bats` test suite partitioning**: Split the 489-second NTFS bottleneck into `tests/integration/check_lint.bats` (39 worktree/flag tests, ~137s) and `tests/integration/check_lint_snapshot.bats` (34 committed-snapshot `--ref`/`--base`, editable `.pth`, and `uv` drift tests, ~132s), cutting wall-clock execution time by 72% while preserving 100% test coverage.
- **Test runner parallel batch retuning**: Retuned `CGW_SLOW_FILES` in `tests/run.sh` to match empirical parallel load measurements, placing the 7 heaviest files in the slow batch so the default fast run completes in < 3 minutes without unindexed bottlenecks.
- **Continuous test static analysis**: Added Bats ShellCheck linting (`--shell=bash --severity=error tests/unit/*.bats tests/integration/*.bats`) to `.github/workflows/branch-protection.yml` to prevent SC2314 regressions permanently.

### Documentation

- Added `TESTING_GUIDE.md` establishing the test suite baseline, architectural structure, and test suite hardening metrics.
- Added walkthrough guide for the in-process git guardrail mod (`docs/mods/walkthrough.md`).

## v0.13.1 (2026-10-07)

> Changes since `v0.13.0`

### Bug Fixes

- **Guardrail CRLF line continuations**: `hooks/_guardrail_core.sh` strips carriage returns before joining backslash-newline continuations. On Windows, `jq.exe` emits CRLF, so a wrapped dangerous command (e.g. `git reset \<CRLF> --hard`) was not joined and slipped past the classifier. Covered by a new bats regression test.

### Documentation

- `error-recovery.md` notes that `configure.sh` retires the Claude Code shell hook automatically when the `git-guardrail` mod is active.

## v0.13.0 (2026-10-07)

> Changes since `v0.12.0`

### New Features

- **Legacy Claude Code guardrail retirement**: when the in-process `git-guardrail` mod is deployed (`~/.claude/mods/git-guardrail`) and wired up via `CLAUDE_CODE_PLUGIN_DIRS`, `configure.sh` (and so `cgw-install.cmd` / `cgw-batch-install.cmd`) no longer installs `cc-block-dangerous-git.sh`, and retires an existing install: the `PreToolUse` entry is removed (other hooks kept) and the stock scripts are deleted, while customised copies are kept with a warning. Machines without the mod keep the shell hook. The Antigravity guardrail is unaffected.

## v0.12.0 (2026-10-07)

> Changes since `v0.11.1`

### New Features

- **Hermetic non-interactive Git environment enforcement**: `_config.sh` exports `GIT_TERMINAL_PROMPT=0`, `GIT_PAGER=cat`, `GIT_EDITOR=:`, `GIT_SEQUENCE_EDITOR=:`, and `GIT_OPTIONAL_LOCKS=0` when `CGW_NON_INTERACTIVE=1` is active, eliminating background index lock contention and preventing interactive prompt freezes. On Windows, `GIT_ICASE_PATHSPECS=1` is automatically exported to match NTFS filesystem semantics (opt-out with `CGW_ICASE_PATHSPECS=0`).
- **Reflog action provenance**: all mutating CGW wrappers stamp `${CGW_REFLOG_PREFIX:-cgw}: <script_basename>` via `GIT_REFLOG_ACTION`, enabling filtered auditing and disaster recovery via `recover.sh reflog --cgw-only` and provenance display in `undo_last.sh`.
- **`sync_cgw_tooling.sh`**: one reproducible step to refresh a project's vendored CGW tooling. It refuses a dirty tree, copies `scripts/git/*.sh` from a CGW checkout (never deleting, skipping itself), runs `configure.sh --overwrite-hooks` for the hooks and `.claude/`/`.agents/` twins, optionally copies the skill (`--extra-skill-dst`) and the slash-command skill with links adapted (`--extra-cmd-dst`) to forked locations, and commits everything as one `chore: sync CGW git tooling` commit.
- **uv drift gate in `check_lint.sh`**: with a typechecker configured, a `uv.lock` and `uv` on PATH, `uv sync --check ${CGW_UV_SYNC_ARGS:---group dev}` runs first. A stale `.venv` now fails with `[FAIL] .venv is out of date with uv.lock; remedy: uv sync ...` (exit 2, like any typecheck failure) instead of a confusing import error from the typechecker. `--skip-typecheck` skips it.
- **Upstream overlap reconciliation**: `/auto-git-workflow-cmd` scans for uncommitted paths that also appear upstream and prompts for diff reconciliation before committing or syncing.

### Behaviour changes

- **`commit_enhanced.sh -m` is rejected explicitly** ("there is no -m flag: pass the message as the one quoted positional argument") instead of storing `-m` as the message and then failing on the real one with unrelated `--only` advice. The skill now says so, and that a multi-line message is the one positional argument.
- **`cgw_confirm` non-interactive abort** now says that no `--yes` exists for the prompt by design and to run the command in your own terminal. The skill documents deciding keep-or-drop for a colliding local change with `git merge-file -p <local> <base> <upstream>`.

### Tests & Tooling

- **Hermetic test harness isolation**: `tests/helpers/setup.bash` unsets ambient `CGW_*` env and exports `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, and `GIT_CEILING_DIRECTORIES` to isolate tests from host git configuration.
- **CI shfmt pinned**: updated `shfmt` download in `branch-protection.yml` to v3.13.0.

## v0.11.1 (2026-10-05)

> Changes since `v0.11.0`

### Behaviour changes

- **Guardrail: quoting a command word no longer hides it.** `cgw_guardrail_classify` used to delete every quoted span before matching, so `git "push" --force` or `git 'commit' -m x` slipped past the agent guardrail while the shell ran them unquoted. Quotes are now stripped but their content is kept as one token: a quoted single word matches like its unquoted form, while a quoted sentence (a commit message, PR title, `echo`/`grep` argument, even one containing `;`/`|`/`&` or newlines) stays a single non-matching token. The classifier still never identifies the executable, so `echo git commit` is redirected quoted or not, the same way `env git commit` is caught.
- **`check_lint.sh --ref` exits `3` when the snapshot cannot be prepared** (unresolvable `--ref`/`--base`, pushed-file discovery, temp dir, extract, cd). Previously these exited `1`, which `push_validated.sh` treated as an overridable lint failure. `3` means the checks did not run: `push_validated.sh --pushed-only` now stops with "Could not check the pushed snapshot" and never offers the "push anyway" prompt. `--worktree` or `--skip-lint` remain the explicit bypasses. Exit codes: `0` ok, `1` lint/markdown, `2` typecheck, `3` setup failure.

### Bug Fixes

- **Editable installs no longer leak the working tree into the snapshot typecheck.** Cause: a src-layout editable install leaves a venv `.pth` pointing at `<project>/src`, so a committed file importing an uncommitted module (a forgotten `git add new.py`) resolved to the working-tree copy and mypy, pyright and pyrefly all passed on code CI rejects. `--ref` runs now put a `sitecustomize` on `PYTHONPATH` (chained to any existing one, kept outside the snapshot) that drops `sys.path` entries under the project root, except the snapshot and the interpreter prefixes, and setuptools `__editable__` finders. See `docs/KNOWN_ISSUES.md` for the remaining limits (`tsc`, clang-tidy).
- **`--base` resolves through `refs/remotes/<remote>/<branch>`** so a local branch or tag named like the remote branch cannot shadow it.
- **Non-ASCII file names are kept** when discovering pushed files (`core.quotePath=false`).
- **Markdown scope in `--ref` mode follows `CGW_MARKDOWNLINT_PATHS`** (`:(glob)` pathspecs, root-level files included) and only `.md`/`.markdown` files reach markdownlint.
- `get_python_path` honours `CGW_VENV_ROOT`, so snapshot runs use the project's `.venv`.
- **Guardrail dequoting follows shell backslash escapes.** A quoted message with escaped inner quotes (`commit_enhanced.sh "say \"git commit is\" dangerous"`) was split at the first `\"` and blocked as `git commit`. Outside quotes and inside `"..."` a backslash pair is now content, so `\"` neither opens nor closes a span; inside `'...'` a backslash stays literal and the first `'` closes.

### Documentation

- `README.md` and `docs/` realigned with the scripts and CI: `--pushed-only` gate and exit codes, `branch_cleanup.sh`/`clean_build.sh` flags, `tests/run.sh` modes, guardrail behaviour, installer names and uninstall steps, and refreshed `KNOWN_ISSUES.md`.

## v0.11.0 (2026-10-04)

> Changes since `v0.10.0`

### New Features

- **Pushed-only gate scope for lint and typecheck:** `push_validated.sh` now supports `--pushed-only` (and `CGW_PUSH_LINT_SCOPE=pushed`) to validate the committed snapshot of the branch being pushed instead of the working tree, allowing pushes to succeed even when unrelated uncommitted work is in progress. `--worktree` forces working-tree scope for a single run.

### Bug Fixes

- **Preserve configured lint and format excludes in file-scoped checks:** `cgw_run_lint_check`, `cgw_run_format_check`, and `cgw_run_lint_fix` now retain `CGW_LINT_EXCLUDES` and `CGW_FORMAT_EXCLUDES` when invoked with an explicit file list (such as in snapshot mode or staged-only commits), preventing excluded paths from blocking validation.
- **Include merge diffs in unpushed file discovery:** `cgw_pushed_files_for_lint` now includes `-m` when scanning unpushed commits (`--not --remotes`), ensuring files modified or resolved in unpushed merge commits are discovered and validated.
- **Fail closed on pushed-file discovery failure:** `check_lint.sh` now verifies the exit status of `cgw_pushed_files_for_lint` and aborts if file discovery fails, rather than silently continuing with an empty scope.
- **Harden snapshot cleanup on Windows:** `check_lint.sh` changes directory out of the temporary snapshot folder before deletion to prevent `rm -rf` access-denied failures on Windows.
- **Protect branch ref resolution against tag shadowing:** `push_validated.sh` now resolves target refs with `refs/heads/` to prevent same-named tags from shadowing branches.

## v0.10.0 (2026-10-03)

> Changes since `v0.9.0`

### Behaviour changes

- **Modify/delete (`DU`) conflicts now halt** in `merge_with_validation.sh`, `cherry_pick_commits.sh` and every other caller of `cgw_resolve_safe_conflicts`, instead of silently `git rm`-ing the file and dropping the other side's changes. The message lists the files and the two choices (`git rm <file>` / `git add <file>`). Set `CGW_AUTO_RESOLVE_MODIFY_DELETE=1` to restore auto-removal for text files; binary files (gitattributes `binary`/`-diff`, or a NUL byte) always halt. Both-deleted (`DD`) is still auto-resolved. See `docs/adr/0005-modify-delete-conflicts-halt.md`.

- **Outdated stock hooks are refreshed on update.** `configure.sh` (and so `cgw-install.cmd` / `cgw-batch-install.cmd`) now replaces an installed `.githooks/pre-commit|pre-push|pre-rebase` that is an unmodified older CGW version, instead of keeping every differing hook as a "locally established" one — which left consumer projects frozen on old hooks and missing later fixes. A hook that matches no CGW version is still kept. No `.bak` is written for a refresh (the old version is in CGW git; the message names the commit). See `docs/adr/0006-refresh-stale-stock-hooks.md`.

- **`worktree_manage.sh link` no longer creates symlinks/junctions.** It writes a real `scripts/git/` directory of shims (marker `.cgw-worktree-shims`) that exec the main worktree's scripts, and no longer links `.githooks` (hooks and `install_hooks.sh` already fall back to the main worktree). Re-running `link` replaces a legacy link. Cause of the change: on Windows, a raw `git worktree remove` follows an NTFS junction and empties the **main** checkout's gitignored `scripts/git` and `.githooks`; only `worktree_manage.sh remove` unlinked first. With no link, any removal method is harmless. The agent guardrail now also blocks raw `git worktree remove` (including `git -C <path> worktree remove`) and points to `worktree_manage.sh remove --execute`.

### New Features

- `tests/run.sh --help` / `--version`; unknown `--` options are now rejected (exit 2) instead of being passed to `find`/`bats` as paths.
- `cgw-batch-install.cmd` now prints `configure.sh` warnings (e.g. a customised hook it kept) under the project, marks it `Updated (with warnings)`, and adds a `Warnings:` count and list to the summary; exit code is unchanged. Previously the log holding them was deleted on success. The batch no longer pre-copies `.githooks/*.bak` itself.
- `merge_pr.sh <N>`: merges a GitHub PR with a merge commit (`gh pr merge --merge`, explicit `--repo`), refuses a non-OPEN PR, and prints the merge SHA with the `rollback_merge.sh --revert` hint. `--retarget <M>` (repeatable) moves stacked PRs onto the merged PR's base after the merge, `--delete-branch` removes the head branch last, `--dry-run` previews. `--squash`/`--rebase` need `--allow-non-merge` in non-interactive mode and warn that the PR can't be reverted as one unit. Before merging it tags the base branch's remote tip as `pre-merge-*` (the merge commit's first parent, so `rollback_merge.sh`'s `HEAD^1` guard accepts it); `--delete-branch` deletes in the PR's head repository (not the base repo, for cross-repository PRs) and the script exits non-zero if that deletion fails. If the PR is still not `MERGED` after `gh pr merge` (merge queue / auto-merge), it reports that and skips `--retarget`/`--delete-branch`. It now refuses to merge unless the base fetch and the `pre-merge` tag (verified to point at the fetched tip) both succeed, and unless the PR's checks are green (`gh pr checks`): pending checks refuse unless `--wait-checks` (`--watch --fail-fast`), failing checks always refuse, and `--skip-checks` bypasses the gate with a warning.
- `rebase_safe.sh --onto <newbase> --upstream <ref>`: git's three-argument `rebase --onto <newbase> <upstream>`, replaying only `<upstream>..HEAD`.
- `worktree_manage.sh add <path> [<branch> [<base>]]` / `--base <ref>`: create the new branch from a base ref instead of HEAD.
- `create_release.sh --allow-non-semver`: tag with any valid ref name (archive/snapshot tags); no `v` prefix is added and the output notes that `release.yml` fires only on `v*`.
- `configure.sh --hooks-only`: refresh only the git hooks (with `--overwrite-hooks` / `--template-dir`) without touching `.cgw.conf`, the skill, command or guardrails.
- `CGW_AUTO_RESOLVE_MODIFY_DELETE` config key (default `0`); `configure.sh` writes it to `.cgw.conf` as a commented opt-in.

### Bug Fixes

- An `index.lock` collision that outlasted `CGW_LOCK_RETRY_ATTEMPTS` returned git's raw `128` from `run_git_with_logging` / `cgw_run_with_lock_retry`, which `merge_with_validation.sh` and the other callers read as "git ran and hit conflicts" — so a merge that never happened could end in `[OK] MERGE SUCCESSFUL`. Both helpers now return `CGW_RC_INDEX_LOCKED` (75) once retries are exhausted. `CGW_LOCK_RETRY_ATTEMPTS=0` (or a non-numeric value) is treated as 1 instead of silently skipping the command.
- `cherry_pick_commits.sh`: when a conflict needs manual resolution (e.g. modify/delete), the EXIT trap aborted the paused pick and switched back to the original branch, so the printed `git add` / `git cherry-pick --continue` steps could not be followed. The pick now stays paused on the target branch.
- A stock-hook refresh in `configure.sh` also refreshes the matching active `.git/hooks/<hook>`, so the follow-up `install_hooks.sh` no longer leaves a `.bak` (ADR 0006). `CGW_TEST_TIMINGS=1 tests/run.sh` now reports timings on machines with `flock` too (it uses the per-file path instead of native `bats --jobs`).
- `stash_work.sh pop` reported an index-lock refusal as "conflicts may need manual resolution" and advised `git stash drop`, although nothing had been applied — following it would delete the only copy of the work. A lock refusal now says the stash was not applied and is still saved.
- Docs: `sync_branches.sh` on protected branches is `--ff-only` and `rollback_merge.sh --non-interactive` only auto-picks a `pre-merge` tag equal to `HEAD^1`; README and `docs/usage.md` described the old rebase / "latest backup" behaviour.
- `rebase_safe.sh` counted *unpushed* commits as "already pushed" (`origin/<br>..HEAD`), so the published-history warning fired for local-only work and stayed silent for pushed commits. It now counts commits reachable from `${CGW_REMOTE}/*`, matching `hooks/pre-rebase`; `--squash-last` uses the same count.
- `worktree_manage.sh add` exited 1 after a successful add.

## v0.9.0 (2026-10-01)

> Changes since `v0.8.0`

### Behaviour changes

- `cherry_pick_commits.sh` records the source commit (`cherry-pick -x`, also on `--only` partial picks); opt out with `--no-x`.
- `rollback_merge.sh` separates the reset point (hard mode) from the merge under revert (`--revert`); `--revert` never reverts `HEAD~1` or a tag, hard mode only auto-picks a `pre-merge` tag that is `HEAD^1`, and a revert prints the revert-the-revert step.
- `sync_branches.sh` pulls protected branches `--ff-only` (diverged = refuse + reconcile options) and others `--rebase=merges`.
- `push_validated.sh` adds `--set-upstream` only when the branch has no upstream.

### Bug Fixes

- default ruff args include `--force-exclude` (A4)
- check restore/rollback/checkout results instead of reporting false success (sync, merge, cherry-pick)
- `bisect_helper.sh --run` no longer word-splits quoted arguments
- `commit_enhanced.sh --only` clears pre-staged files on an unborn HEAD
- error output goes to stderr in hooks, `_common.sh` and `branch_cleanup.sh`
- `configure.sh` honours env-only `CGW_NON_INTERACTIVE` (a differing hook is kept, not aborted) and warns when a preserved hook differs from the template, pointing at `--overwrite-hooks` and `.githooks/<hook>.local`
- `configure.sh` / `install_hooks.sh` never overwrite an existing `.bak` (timestamped `.bak.<ts>-<pid>` instead, via `cgw_backup_file`)
- `hooks/pre-push` runs the local test gate only for branch updates (not tag pushes or deletions) and honours `SKIP_TESTS=1`
- `cgw_run_with_lock_retry` streams stderr live; redundant mid-script lock checks removed
- an `index.lock` refusal is no longer misread as a git failure: `run_git_with_logging` / `cgw_run_with_lock_retry` return `CGW_RC_INDEX_LOCKED` (75) when git never ran, and merge, cherry-pick (incl. `--only`) and rebase (`--onto`, squash, `--continue`, `--skip`) stop on it instead of reporting conflicts / "already applied" / "MERGE SUCCESSFUL", running `reset --hard`, or orphaning the rebase auto-stash
- `ensure_no_stale_index_lock` waits out a *fresh* lock even while a merge/rebase/cherry-pick/bisect is in progress (a transient IDE lock no longer breaks `--continue`/merge commits); the in-progress refusal applies only to a stale lock
- `bisect_helper.sh --run` launches the command with the running bash (`${BASH}`), not whatever `bash` is first on `PATH`

### Maintenance

- shellcheck and shfmt clean across `scripts/` and `hooks/`; CI shfmt/shellcheck cover `hooks/`

## v0.8.0 (2026-09-29)

> Changes since `v0.7.0`

### New Features

- decouple template sourcing from target repository roots (4a66634)
- add Antigravity Agents integration and guardrail (71d1296)
- add CGW_FREEFORM_MESSAGE_BRANCHES for upstream PR branch exemption (89a1fd7)
- add automated markdown lint auto-fixing to CGW toolkit (e002340)
- add mandatory CI verification gate to every push (b6e63c0)
- enforce Pro Git 50/72 commit subject-length rule (30cf0eb)
- add cgw-batch-install.cmd to refresh CGW toolkit across multiple projects (c291543)
- fail commit when staged blob diverges from validated working tree (#10) (1d25367)
- fail commit when staged blob diverges from validated working tree (55011a5)

### Bug Fixes

- fail closed on deleted diff-blind files in clean tree scan
- probe node capability for markdownlint detection (131dbe2)
- resolve known issues C1, E1, Obs 1-8 with integration tests (ace6153)
- guard rollback_merge root revert and recover reflog pipefail (e6ceb40)
- accept documented --dry-run in branch_cleanup.sh and clean_build.sh (79f3f81)
- fail closed on partial stages during auto-fix re-stage (1a89f0b)
- use git config for merge conflict style instead of invalid merge flag (5927c58)
- disable markdownlint npx fallback by default in test mocks (b29110a)
- re-verify markdown lint after interactive auto-fix (f9f234e)
- pin CGW_MARKDOWNLINT_CMD in fix_lint.bats to avoid CI-only npx fallback (61fe1ea)
- correct fast-forward claim in CI-gate docs (07a5a6d)
- suppress phantom CRLF divergence in commit guard (bf952c5)
- exclude already-pushed commits in pre-push (39017cb)
- strip commit prefix on bare colon, not colon+space (e9b5e11)
- validate subject-length config as integers (1523c22)
- preserve pre-existing hooks/skill/command dirs in batch install (cc7b50f)
- measure subject line only in commit-length check (fa41e9e)
- conclude merge commits when resolved tree matches HEAD (cb18356)
- fail closed when staged file is missing or unhashable during divergence check (3c39cf3)

### Documentation

- fix MD032 list formatting in CONTEXT.md and ADR 0002 (009c99d)
- reconcile commit-message policy with freeform-branch exemption (b8cb943)
- add ADR 0001 for partial-staging fail-closed decision (63753af)
- fix markdown lint errors (fenced-code-language, emphasis-as-heading) (b99eae4)
- document merge as a valid CGW_MERGE_CONFLICT_STYLE value (a60c264)
- fix markdownlint MD040/MD041 violations flagged by docs-validation CI (17d25d3)
- add ci-verification.md reference doc (5ad04fc)

### Refactoring

- own lint plan and unify preconditions (7e735c0)

### Code Style

- remove trailing blank lines at EOF (3cf9da2)
- apply shfmt formatting to _common.sh and_config.sh (9266437)

### Maintenance

- remove stale docs/STYLE_AUDIT.md and docs/architecture-deepening-plan.md (93b08f0)

### Other Changes

- fix(commit): make --interactive fully interactive; test prompts through it (8bf3c96)
- refactor(configure): drive harness skill installs and prompts from one spec (f74d22b)
- fix(merge): stay on the target branch after a successful merge (afdc02e)
- fix(hooks): honour CGW_SKIP_LINT=1 for every pre-commit check (c612115)
- feat(lint): check and fix a format-only config in every lint entry point (43700ef)
- refactor(lint): run check_lint.sh --modified-only through the lint pipeline (2443541)
- feat(config): validate 0/1 switches and enum settings like integers (649e838)
- refactor(config): define every CGW_* setting once in a config registry (09a3bfe)
- docs(config): bring the options table and cgw.conf.example in line (e8a5f48)
- chore(hooks): stop tracking the generated .githooks/ copies (158f969)
- refactor(commit): pull auto-fix, congruence guard and staging mode out of main() (f5f525d)
- test(commit): pin every interactive auto-fix answer through a pty (cf60f33)
- refactor(configure): register every harness guardrail through one spec-driven registrar (d7bba53)
- feat(configure): merge the Antigravity guardrail entry instead of overwriting its key (bc21fa5)
- fix(configure): judge Antigravity no-jq registration per entry (e63c030)
- refactor(guardrail): share one classifier between the cc and agy guardrails (f4918e0)
- test(guardrail): pin both guardrails to one verdict table across payload shapes (fd4948f)
- fix(install): copy the Antigravity .cmd hook runner into target projects (204ddf6)
- fix(rebase): print a restore command that restores the branch (ca8b976)
- fix(configure): close two guardrail install gaps (ab3a5e9)
- fix(lint): resolve CGW_FORMAT_CMD through the venv in --modified-only (1f99d1d)
- fix(commit): re-check lint after an interactive auto-fix (70ea647)
- feat(agy): add Antigravity guardrail hook runner and skill command integration (73926d8)
- fix(configure): fail loudly when the guardrail jq merge cannot write (eb962ad)
- fix(configure): JSON-escape hook commands on the no-jq write path (85309b2)
- fix(hooks): restore stdin read in cc-block-dangerous-git.sh guardrail (010432a)
- fix(install): resolve bash.exe from PATH, never a project-local bash.cmd (5586a91)
- fix(push): keep a force-with-lease guard on new branches and failed probes (75f67f9)
- fix(create-pr): fail closed on unresolvable origin owner/repo (a9cfd9c)
- fix(branch-cleanup): always protect main/master, remote default and worktree branches (254b9e7)
- fix(merge-conclusion): let commit_enhanced.sh finish a hand-resolved merge (dfde977)
- fix(typecheck-gate): make typecheck failures fatal at push, not bypassable (31c5346)
- feat!: block push on failing typecheck (was hook-only advisory) (1510b0a)
- fix(tests): stop CGW_SOURCE_BRANCH tests depending on ambient .cgw.conf (cc4b344)
- fix(freeform): never exempt source, target, or protected branches (dc3cc0d)
- fix(pre-push): stop two freeform-branch exemption leaks (212fe07)
- fix(create-pr): pass explicit --repo to avoid fork/upstream mistarget (d0e87b3)
- fix(push): use explicit --force-with-lease instead of bare form (b0596e1)
- docs(skill): correct check-ignore, hook, and reconfigure claims (2b7c18c)
- docs(skill): add gitignore-templates reference content (40bebc6)
- docs(skill): add gitignore-templates reference doc (dbc0336)
- fix(configure): fail closed on backup failure, harden .gitignore append (5425ae8)
- fix(configure): back up .cgw.conf on --reconfigure and clarify overwrite prompt (aae464c)
- docs(uninstall): warn about junction recursion in linked worktrees (a452a79)
- docs(worktree): fix unreachable link recovery command (8eac220)
- fix(worktree): validate link targets, allow real dirs on remove (c3ed2e9)
- fix(hooks): support git 2.0-2.4 without --git-common-dir (22554f3)
- fix(worktree): fail closed on unresolvable link/remove paths (f21785d)
- fix(hooks): correct install_hooks --help text for worktree-safe hook path (5536c36)
- fix(hooks): scope guardrail checks to one shell invocation (ab4619a)
- feat(worktree): make CGW tooling reachable from linked git worktrees (710fe3c)
- fix(hooks): fail closed when CGW tooling is unreachable (37fd592)
- fix(commit): validated-set guard blind to --skip-md-lint and no-linter case (bb9b241)
- Install pr-review daemon (2873cb4)
- fix(templates): include new markdownlint-cli2.jsonc files in prior commit (18601a5)
- feat(markdownlint): expand rule baseline, add gitignore-aware tool config (73d6016)
- fix(scripts/git): forward fix_lint.sh flags to its check_lint.sh verification (bb37e4d)
- feat(cherry-pick): add --only partial-pick support (9c5af04)
- docs(skill): add wrapper flag reference and conflict rules (b8f3237)
- feat(configure): annotate conf options, add CGW_MERGE_MODE (c3b5dda)
- fix(scripts/git): invoke check_lint.sh via bash to survive non-executable git mode (4db6937)
- fix(scripts/git): close top wrapper gaps from round-1 report (7871ef6)

## v0.7.0 (2026-07-09)

> Changes since `v0.6.0`

### New Features

- protect diverged skip-worktree local files across branch sync (69dcb1d)

### Documentation

- document skip-worktree sync protection in README, usage.md, configuration.md (76c9677)
- bring README up to date with v0.6.0 script additions and integration details (16a5f19)

## v0.6.0 (2026-07-07)

> Changes since `v0.5.0`

### New Features

- state-aware menu with repo-scan suggestions in auto-git-workflow command (f343d00)
- redesign auto-git-workflow-cmd as a git-operations menu (33403d0)
- add branch_diff, pr_checkout, md_toc scripts (625ac56)
- non-interactive drop/clear in stash_work.sh (+tests, docs) (a08ffb9)

### Bug Fixes

- add --version heading override and cumulative --prepend to changelog_generate.sh (f12cb07)
- address Copilot review — quote scan refs, suppress rev-parse stderr, widen doc-verifier script pattern (906eaad)
- align configure.sh root detection with _config.sh (cwd-first discovery) (8bc6605)
- resolve PROJECT_ROOT via git discovery from cwd, not script location (31a2edc)
- pin PROJECT_ROOT to scratch repo in verify_skill_commands dry-runs (4b74e82)
- block git rm -f/--force in dangerous-git guardrail (822c556)
- scope pre-commit hook lint to CGW_LINT_EXTENSIONS (skip non-Python staged files) (ca9576d)
- add missing auto-git-workflow-cmd.md (menu redesign file was never staged) (dfd6c44)
- hide auto-git-workflow skill from slash menu (user-invocable: false) (4b8bbcb)
- surface git's error text when --only staging genuinely fails (8e6ef76)
- make check_lint.sh --modified-only format check non-blocking (1ea22cd)
- scope --only force-add to concrete tracked paths, not the whole pathspec (d0c56b9)
- force-add tracked paths in commit_enhanced.sh --only and test seed helpers (1a9f1d8)
- label non-blocking FORMAT CHECK section as WARN, not FAILED (bcca374)
- make local format check non-blocking, matching CI's shfmt policy (ff3d80b)
- guard add-then-delete local files in merge (Charlie CI G-follow-up) (a7890eb)
- neutralize origin/HEAD detection exit code so sourcing survives missing ref (a51776c)
- remove dead code flagged by shellcheck warnings (aea5bf4)
- scope commit-gate code quality to staged files; close review gaps (f94a94e)
- scope markdown-lint, add {files} placeholder, guard local-only files in merge/cherry-pick (31586d9)
- close Tier-1 safety-layer gaps and align skill with Anthropic guidelines (3411006)
- use target_branch instead of HEAD in push_validated.sh behind/ahead checks (7bab0b3)
- replace awk field extraction with parameter expansion in recover.sh (47e14b6)
- replace sed indentation with printf while-read; drop SC2001 disable comment (fd0b4de)
- replace unquoted string loops with read -ra arrays to prevent word-split on paths with spaces (5bcc643)
- changelog body-line noise; write v0.5.0 CHANGELOG.md (1d7a754)

### Internal (CI / tests / lint plumbing)

- fix bats --jobs race conditions and index-lock isolation in CI (ef7ad3b, 8448101, d1d7115, 03b650c)
- align CI shellcheck severity with local config; fix clock-skew test for UTC/local mismatch (506a7df, 2e5cad0)
- default CGW_SOURCE_BRANCH in merge_docs.bats and validate_branches.bats harnesses after main merge (a07126d, 44fbdd3)
- preserve original bats --jobs directory args when nothing is filtered (8d23f75)

### Documentation

- add git-recipes and document new scripts (e9e9431)
- add conflict-investigation, merge-conclusion, and published-rebase guidance to skill (fc76e16)
- add resolving-merge-conflicts reference to skill (0dfa959)
- name pyrefly as the configured Python typechecker default in SKILL.md (0cdad9c)
- verify and improve auto-git-workflow skill accuracy (a5143dc)
- add Globals/Arguments/Returns headers to undocumented functions (4364371)
- update README — add recover.sh, worktree_manage.sh, check_local_files.sh; fix install, hooks, config table (6245161)

### Refactoring

- auto-detect target branch at runtime, make source explicit (fb5233f)

### Tests

- skip slow common.bats locally in run.sh (CI runs full; CGW_RUN_SLOW=1 overrides) (c1845ae)
- iteratively expand the auto-git-workflow eval benchmark from 20 to 66 trajectory-scoped cases with step-efficiency checks (e384bd4, 48cc6b7, 4cb008d, c8b20c1, 34df57e)
- add merge_docs.bats missed from the review-fixes commit (4345b1b)

### Code Style

- shfmt reformats — multi-line compound commands and alignment (2a8c54b)

### Maintenance

- upgrade actions/checkout v4 → v7 (node24 runtime) (b3e2cbb)
- ignore docs/progit.txt, progit.pdf, SHELL_STYLE_GUIDE.md (438462c)

## v0.5.0 (2026-06-01)

> Changes since `v0.4.0`

### New Features

- cgw-install.cmd — offer to install jq via winget if not found (PI-07) (c782c2c)
- add signing support, recover.sh, pre-rebase hook, worktree_manage.sh (98387f0)

### Bug Fixes

- guardrail false positives — strip quoted strings before pattern matching (d4f20ac)
- configure.sh — add Python fallback for PreToolUse guardrail when jq is not available (70f4c52)
- cgw-install.cmd — add pre-rebase to PI-04 check, copy step, backup, and summaries; remove hardcoded script count (21364b4)
- Pro Git audit — worktree-safe rebase detection, NUL conflict paths, exact path matching, changelog separators, bisect ref (e92b00f)

### Documentation

- update skill, script-reference, usage, configuration, installation for new tools; fix pre-commit CGW_SKIP_TYPECHECK bug (6a2cf34)

## v0.4.0 (2026-05-26)

> Changes since `v0.3.2`

### New Features

- add cgw_rev_count / cgw_remote_reachable / cgw_remote_branch_exists to_common.sh (393b0b2)
- auto-detect typechecker in configure.sh (pyrefly-first for Python) (5548fff)
- add CGW_TYPECHECK_CMD non-blocking typecheck step to pre-commit hook (e150941)

### Bug Fixes

- preserve empty CGW_TYPECHECK_CHECK_ARGS for pyright (use ${var-default} not ${var:-default}) (eaabf94)

### Documentation

- improve auto-git-workflow skill — thin runner command, verified harness, sync helper (fa06e8c)

### Tests

- add skip-guards for jq/typechecker env deps; fix git add -f for global gitignore (b609db0)

## v0.3.2 (2026-05-12)

> Changes since `v0.3.1`

### New Features

- auto-recover stale .git/index.lock in all mutating scripts (2d12b16)
- add PreToolUse harness guardrail for defense-in-depth (2594017)
- add CGW_LOCAL_FILES_EXEMPT to allow specific files through local-only protection (19dc033)

### Bug Fixes

- drop user-invocable on skill so /auto-git-workflow isn't duplicated (7ef5ea6)
- allow staged deletions of local-only files to pass through commit and push (66ba523)
- move Installing X... echo inside install functions so reconfigure shows no-op correctly (963e9ec)
- export CGW_NON_INTERACTIVE in no-TTY auto-detect so cgw_confirm resolves correctly (828cb6c)
- cgw_confirm accepts abbreviated y/yes/n/no inputs (case-insensitive) (f654635)
- source _common.sh in configure.sh so cgw_confirm resolves correctly (bca5c48)
- lowercase cgw_confirm abort message to match test expectation (fca6d70)
- prevent MSYS path conversion corrupting PreToolUse guardrail registration (22a4109)
- strip inline comments after .cgw.conf values in _config.sh (4c1d491)
- tolerate CRLF .cgw.conf line endings in _config.sh (bb9eb18)

### Documentation

- broaden skill description and fix slash-command Section B raw-git contradiction (97c2840)
- pin interactive-confirmation in CONTEXT.md, record #A and #B in deepening plan (fcbdf26)
- add lint-pipeline and commit-message-format terms to CONTEXT.md, mark #6 done (da51b7b)
- track architectural-deepening review status and queue candidate #6 (647ac7e)

### Refactoring

- share repo via setup_file for read-only test files (79309d5)
- adopt cgw_confirm across 15 scripts (21170db)
- add cgw_confirm interactive prompt helper (6f0e208)
- pre-commit hook adopts cgw_run_lint_check (4580afe)
- extract lint pipeline helpers to _common.sh (fb0e9b0)
- adopt run_tool_with_logging in commit_enhanced, fix pre-commit CGW_LINT_CMD, fix re-stage drift (5161461)
- extract cgw_resolve_lint_binary (sub-candidate C) (b268b66)
- extract cgw_validate_commit_message (sub-candidate B) (79b02c4)
- centralize conflict-resolution policy in _common.sh (b05f30e)
- centralize local-only file matching in _common.sh (c44a6a0)
- extract backup-tag registry module to _common.sh (c070a22)

### Tests

- lock down behavior gaps for branch-state refactor (#C1+#C2+#C3) (267c0cf)
- close lint test-coverage gap (auto-fix, format, markdownlint, --no-venv, prefix-strict) (9a96466)

### Maintenance

- remove old install.cmd (superseded by cgw-install.cmd) (8a8913f)
- rename install.cmd to cgw-install.cmd for clarity (1029aab)
- remove clean_pycache.cmd helper script (ae9fbbf)
- let tests/run.sh accept path arguments for partial runs (d88dc12)
- enable parallel test runner via xargs -P (5e3fe65)

## v0.3.1 (2026-04-23)

> Changes since `v0.3.0`

### Documentation

- align documentation with v0.3.0 codebase changes (d2d0cc0)

## v0.3.0 (2026-04-23)

> Changes since `v0.2.1`

### Bug Fixes

- apply Google Shell Style Guide -- eval, pipe-to-while, STDERR routing, ${var} consistency (d1e120c)
- respect pre-staged files in non-interactive commit, add --only/--all flags (94f4ea5)

### Documentation

- document new staging behavior, --only/--all flags, and --no-venv on push_validated (99d6042)
- add Pro Git book PDF as offline reference (9bb29dd)

### Maintenance

- add clean_pycache.cmd helper for clearing `__pycache__` and Claude temp files (4909314)

## v0.2.1 (2026-04-17)

> Changes since `v0.2.0`

### Bug Fixes

- expand ${CGW_REMOTE} in dry-run output so preview mirrors real command (5a72686)

## v0.2.0 (2026-04-17)

> Changes since `v0.1.0`

### New Features

- add --source/--target overrides, CGW_REMOTE, tag-PID, Bash 3.2 fixes, conflict handlers (8fa67f4)

### Documentation

- align README, docs/, skill/ with CGW_REMOTE, --source/--target overrides, tag-PID naming (2be3840)

## v0.1.0 (2026-04-14)

Initial release.

### New Features

- improve sync_branches.sh with dry-run, --branch, --prune flags and add integration tests (ff03d2a)
- add branch_cleanup, changelog_generate, undo_last, pre-push hook (Pro Git audit) (4d32ece)
- add bisect_helper.sh and rebase_safe.sh (Pro Git Ch3/Ch7) (8a9a4d7)
- add C/C++ lint detection (clang-tidy, cppcheck, clang-format) to configure.sh (d15e18f)
- add install.cmd and drop-in installation benchmark (a20e33a)
- add C/C++ lint detection (clang-tidy, cppcheck, clang-format) to configure.sh (e8be39f)
- add install.cmd and drop-in installation benchmark (5c5483d)
- add PR workflow, --skip-lint flags, and ShellCheck compliance (eeb62bc)

### Bug Fixes

- reconfigure now uses fresh auto-detected branches, not stale .cgw.conf values (90091fb)
- address Charlie CI review -- echo( for meta-chars, EXIT_CODE across endlocal, configure.sh failure exit, CGW_LINT_EXTENSIONS +x, auto-create local tracking branch (0f85a5a)
- resolve shellcheck SC2034 and SC2001 warnings in CI (17beee8)
- harden install.cmd against special-char paths, UNC pushd, self-install, and partial failures (ac6fd2c)
- use +x pattern for all CGW_LINT/FORMAT vars in_config.sh to respect empty overrides (326dd0c)
- add Git Bash to PATH in installer and fix configure.sh source-branch detection (6ba9756)
- replace non-ASCII characters in scripts for Windows shellcheck compatibility (2d6caa2)
- address all 10 Charlie CI review findings (a793b75)
- add readline (-e) to free-text read prompts so arrow keys work (a4e114e)
- configure.sh no longer modifies .gitignore; preserves branch settings on reconfigure (f767ca3)
- resolve CGW_ALL_PREFIXES unbound variable in configure.sh pre-push hook install (515fee0)
- add cgw.conf.example to .gitignore during installation (0b80283)
- skip branch prompts when not reconfiguring, fix summary values, platform-neutral error messages (b821319)
- normalize y/yes for reconfigure prompt in configure.sh (57d6d54)
- configure.sh gracefully handles re-run after install cleanup (already-installed hook/skill) (512b2c0)
- normalize y/yes responses in configure.sh prompts for branches and yes/no questions (32bdf30)
- use pushd/popd instead of bash cd to avoid MSYS2 path translation failure (f1fe0f3)
- rewrite install.cmd with goto pattern to avoid CMD if/else fall-through (5355510)
- install.cmd PI-02 if/else fall-through and PI-03 head command (e531a19)
- skip branch prompts when not reconfiguring, fix summary values, platform-neutral error messages (07217d3)
- normalize y/yes for reconfigure prompt in configure.sh (cc39951)
- configure.sh gracefully handles re-run after install cleanup (already-installed hook/skill) (7a0f2fa)
- normalize y/yes responses in configure.sh prompts for branches and yes/no questions (e87a306)
- use pushd/popd instead of bash cd to avoid MSYS2 path translation failure (52961ad)
- rewrite install.cmd with goto pattern to avoid CMD if/else fall-through (982f3cf)
- install.cmd PI-02 if/else fall-through and PI-03 head command (09df522)
- decouple format from lint in commit_enhanced, self-contained config warn (0af3b42)
- CGW_LINT_CMD empty-string disable, revert hide_gh to safe shim (b232bdf)
- address Charlie CI round-3 — config regexes, fetch warning, R1 msg, pr_url, CGW_SKIP_LINT, SC2086 (d044fdf)
- address Charlie CI round-2 review — harden config loader, add fetch, escape sed &, fix mock (b7a525a)
- address 9 Charlie CI PR #2 review issues (1477381)
- env vars now take priority over .cgw.conf (save/restore pattern) (1ee06da)
- correct 5 unit test failures — grep double-output, bats stderr capture, pipe quoting, test repo root (710c442)
- address Charlie CI feedback — lint flow, blocking, shellcheck compliance (25c510e)
- escape pipe chars in sed replacement for hook pattern generation (79b8a94)

### Documentation

- reorganize README into focused docs/, add --global skill install, improve installer UX (dc76f8c)
- align docs/skill/code — test counts, backup tags, --revert, --include-merges (c56d116)
- align all documentation and skill with current codebase (25 scripts, pre-push hook) (4a23beb)
- add release workflow and align documentation to current codebase (6a89404)
- align all documentation with current codebase state (audit fixes) (717643f)
- align skill docs with actual script implementations (5c019b6)
- add release workflow and align documentation to current codebase (e899e30)
- align all documentation with current codebase state (audit fixes) (dd345db)
- align skill docs with actual script implementations (f11796e)

### Tests

- align --reconfigure test with 90091fb fresh-detection behavior (61f6073)
- add integration tests for 10 previously uncovered scripts; fix branch_cleanup exit code (8433bf3)
- fix all integration test failures (92/92 passing) (d1262b8)
- add bats-core testing pipeline for all CGW scripts (a6bda3b)

### Code Style

- reformat all scripts from tabs to 2-space indent (shfmt -i 2 -ci) (e3fc729)
- add prompt hint text to configure.sh branch and local-files inputs (4b1381e)
- apply BATCH_STYLE_GUIDE to install.cmd (rem, quoted sets, exit /b, CRLF) (63caa3f)
- add prompt hint text to configure.sh branch and local-files inputs (58a6be9)
- apply BATCH_STYLE_GUIDE to install.cmd (rem, quoted sets, exit /b, CRLF) (03efe00)
- apply shfmt formatting across all scripts (44b7d1c)

### Maintenance

- add internal dev files to .gitignore (2d8c4f2)
- add Charlie CI agent config and GitHub Actions workflows (42c3590)
- add contributor info (0dfcdfd)
