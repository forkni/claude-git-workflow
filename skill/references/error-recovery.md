# Error Recovery

## Contents

- PreToolUse Guardrail
- Lint Failures
- Push Failures
- Remote Hung or Unreachable (exit 124)
- CI Failures
- Merge Rollback
- Branch Sync Issues
- Rebase Issues (rebase_safe.sh)
- Bisect Stuck Session
- Undo Operations
- Committed a Secret or Local-Only File
- No Changes to Commit
- Lock File Auto-Recovery
- CGW Not Found (Linked Worktree)
- Log Files

## PreToolUse Guardrail

If Claude Code blocks a command with `BLOCKED: ...`, the CGW harness guardrail is active. The block message includes a redirect to the correct CGW wrapper script.

**Block message format:**

```text
BLOCKED: Command matched dangerous pattern "<pattern>".
<redirect — the CGW wrapper to use instead>
The user has prevented you from doing this.
```

**Normal response:** follow the redirect. For example, replace `git commit -m "..."` with `./scripts/git/commit_enhanced.sh "..."`.

**Temporary disable** (current shell session only):

```bash
export SKIP_CGW_GUARDRAIL=1
# Run your command
unset SKIP_CGW_GUARDRAIL
```

**Permanent uninstall:**

> If the `git-guardrail` mod is deployed and wired (`CLAUDE_CODE_PLUGIN_DIRS`), `configure.sh` retires this shell hook automatically; the steps below are only for removing it by hand. Likewise, when `~/.gemini/config/hooks.json` registers `~/.claude/tools/git_guardrail.py`, `configure.sh` retires the Antigravity shell hook (`.agents/hooks/`, `.agents/hooks.json`).

1. Remove the PreToolUse entry from `.claude/settings.json` (delete the object whose `command` contains `cc-block-dangerous-git`)
2. Delete `.claude/hooks/cc-block-dangerous-git.sh` and the shared classifier next to it, `.claude/hooks/_guardrail_core.sh`

**Reinstall:** re-run `./scripts/git/configure.sh` and answer yes to the guardrail prompt.

---

## Lint Failures

**Auto-fix and retry:**

```bash
./scripts/git/fix_lint.sh       # Auto-fix
./scripts/git/check_lint.sh     # Verify fixed
./scripts/git/commit_enhanced.sh "feat: your message"  # Retry commit
```

**If no linter is configured** (`CGW_LINT_CMD=""`): lint steps are skipped automatically.

**Markdown lint on local-only files**: ignore — `CLAUDE.md`, `MEMORY.md`, etc. are never committed.

**Markdown-lint failure in files the push does not touch** (old errors, gitignored docs): re-push with
`push_validated.sh --skip-md-lint`. `--skip-lint` also skips the typecheck, so reserve it for real
code-lint bypasses.

---

## Push Failures

**Use `push_validated.sh` for all pushes** — it provides better error context:

```bash
./scripts/git/push_validated.sh
```

Common failures and fixes:

1. **Remote has diverged**: `./scripts/git/sync_branches.sh` then retry push
2. **Auth failure**: check SSH key or token configuration
3. **Branch protection**: resolve via PR workflow
4. **Behind remote**: `./scripts/git/sync_branches.sh` to pull --rebase before pushing
5. **Exit 124 / "timed out after Ns"**: the remote hung; see the next section

**Raw fallback** (if push_validated.sh unavailable):

```bash
git pull --rebase origin <branch>
git push origin <branch>
```

---

## Remote Hung or Unreachable (exit 124)

Network git calls (fetch, push, pull, `ls-remote`, remote prune, tag push) run under GNU `timeout`
for `CGW_NET_TIMEOUT` seconds (default `600`). A hang ends with exit `124` and this message:

```text
[ERROR] git <op> timed out after <N>s (remote unreachable or hung). Raise the limit, or set 0 to disable it: CGW_NET_TIMEOUT=<seconds>
```

Exit `124` means the remote did not answer, not that the push or fetch was rejected. Nothing was
changed on the remote side by the call that timed out.

1. **Check the remote**: `git ls-remote --heads origin` by hand, or open the host's status page. A VPN,
   proxy or captive portal is the usual cause.
2. **Slow but working** (large push, slow link, or a pre-push hook that runs a long test suite:
   push time includes the hook): retry with a higher limit, for example
   `CGW_NET_TIMEOUT=1200 ./scripts/git/push_validated.sh`, or set `CGW_NET_TIMEOUT` in `.cgw.conf`.
3. **No limit wanted**: `CGW_NET_TIMEOUT=0` runs plain git.
4. **Do not loop**: retrying the same call against an unreachable remote only repeats the wait. Fix
   the connection first, then run the script once.

Timeouts need GNU `timeout`. Where it is missing (or the `timeout` found is Windows `timeout.exe`),
the helper runs plain git, so no limit applies. `verify_ci.sh --timeout` (CI polling) is a separate setting.

---

## CI Failures

A push passing every local check can still turn up red once GitHub Actions runs —
that's what `./scripts/git/verify_ci.sh` (SKILL.md Rule 6, [ci-verification.md](ci-verification.md))
catches: exit `1` with a `CI: red <workflow> <url>` line per failed run, then `CI: note` lines with
the annotations of the failed jobs. A note that says the job was not started (a spending limit, no
runner) is not a code failure: report it to the user. This section is the fix-loop reference: map the failing `branch-protection.yml` job to a local repro command,
fix, then re-promote through the wrappers.

**Read the failing steps only, not the whole log:**

```bash
gh run view <run-id> --log-failed
```

**Map the job to a local reproduction:**

| Failing job/step | Local reproduction |
|---|---|
| `validate` — local-file check | `bash scripts/git/check_local_files.sh` |
| `validate` — `.gitattributes` check | `./scripts/git/setup_attributes.sh --dry-run` (regenerate with no flag if it drifted) |
| `lint` — ShellCheck (blocking) | `shellcheck -x --source-path=scripts/git scripts/git/*.sh` |
| `lint` — shfmt (advisory, `continue-on-error`) | `shfmt -d -i 2 -ci scripts/` |
| `test` — Bats suite | `tests/run.sh` (or `bats tests/unit/ tests/integration/` to isolate one failure) |
| `docs-validation.yml` (any job) | All steps carry `continue-on-error: true` — always concludes `success`; a red *step* here is advisory, not a gate. Fix at leisure, don't block on it. |

**Infrastructural failure** (runner outage, transient network/auth error unrelated to the
diff) — try one rerun before touching code:

```bash
gh run rerun <run-id> --failed
```

**Otherwise, fix and re-promote through the wrappers** — never bypass Rule 1, and never
commit the fix directly on `CGW_TARGET_BRANCH`; author it on `CGW_SOURCE_BRANCH`:

```bash
./scripts/git/commit_enhanced.sh --non-interactive "fix: <what CI caught>"
./scripts/git/push_validated.sh --non-interactive --skip-lint
```

Then re-run `./scripts/git/verify_ci.sh --branch <branch>` (or `--pr N --sha <new sha>`) against the new SHA.
Bounded by `CGW_CI_MAX_FIX_ROUNDS` (default 3) — exhausted means stop and report, not
silently give up or claim success while a run is still red.

---

## Merge Rollback

When you need to undo a merge to the target branch:

```bash
# Interactive (shows options):
./scripts/git/rollback_merge.sh

# Non-interactive (uses the latest backup tag only if it is HEAD^1, else refuses):
./scripts/git/rollback_merge.sh --non-interactive

# Dry-run (shows target without resetting):
./scripts/git/rollback_merge.sh --dry-run

# Specific target:
./scripts/git/rollback_merge.sh --non-interactive --target pre-merge-20260101_120000-12345
```

Hard mode resets to a **reset point**. Interactive mode offers:

1. Latest `pre-merge-*` tag (recommended; warns if it is an older ancestor of `HEAD^1`,
   rejects tags that are `HEAD` itself or unrelated to the branch)
2. Specific commit hash

It prints how many commits will be discarded and requires typing `ROLLBACK` to confirm.
Force-push warning shown afterward. `--target` with a tag, hash or `HEAD~1` is always
honoured.

**Safe revert (preserves history — preferred for shared/already-pushed branches):**

```bash
# Creates a new revert commit instead of resetting — no force-push needed:
./scripts/git/rollback_merge.sh --revert

# Revert a specific merge commit (requires merge commit hash):
./scripts/git/rollback_merge.sh --revert --target <merge-commit-hash>
```

`--revert` undoes the **merge under revert**, which defaults to `HEAD` and only when `HEAD`
is a merge commit (non-interactive refuses otherwise). It never falls back to `HEAD~1` or a
backup tag: on a `--no-ff` history `HEAD~1` is the *previous* merge, and reverting it would
undo unrelated work.

**Re-merging after a revert: revert the revert first.** The revert undoes the merge's
*changes* but git still considers the branch merged, so merging it again brings in only the
commits made since -- the original work silently stays out. Before promoting the same branch
again, undo the revert (the script prints the exact command with the revert's SHA):

```bash
git revert <revert-sha>          # restores the reverted changes on the target branch
./scripts/git/merge_with_validation.sh   # now merge the branch (with its new commits) again
```

Alternatively, rebase or recreate the feature branch as new commits and merge that.

**Manual rollback** (if script unavailable):

```bash
git checkout main
git reset --hard pre-merge-<timestamp>-<pid>
git checkout development
```

---

## Branch Sync Issues

If local and remote have diverged:

```bash
./scripts/git/sync_branches.sh           # sync current branch
./scripts/git/sync_branches.sh --all     # sync both source and target branches
```

If rebase fails (conflicting local commits):

```bash
git rebase --abort      # abort the failed rebase
git status              # check current state
# Resolve conflicts manually, then:
git rebase --continue
```

---

## Rebase Issues (rebase_safe.sh)

If `rebase_safe.sh` hits conflicts mid-rebase:

```bash
# Resolve conflicting files, then:
git add <resolved-files>
./scripts/git/rebase_safe.sh --continue

# To abandon the rebase entirely:
./scripts/git/rebase_safe.sh --abort

# To skip the conflicting commit:
./scripts/git/rebase_safe.sh --skip
```

Restore from backup tag if needed (after the rebase has completed or been
aborted, with the rebased branch checked out):

```bash
git reset --hard pre-rebase-<timestamp>-<pid>
```

---

## Bisect Stuck Session

If a `bisect_helper.sh` session gets interrupted or abandoned:

```bash
./scripts/git/bisect_helper.sh --abort   # resets bisect and returns to original branch
```

If `--abort` could not return you (the backup tag only marks where the session started):

```bash
git bisect reset                 # leave bisect mode
git switch <original-branch>     # not `git checkout <tag>` -- that detaches HEAD
git log --oneline -1 pre-bisect-<timestamp>-<pid>   # confirm the starting commit
```

---

## Undo Operations

Use `undo_last.sh` to recover from common commit mistakes:

```bash
# Undo most recent commit (changes remain staged):
./scripts/git/undo_last.sh commit

# Remove a file from the staging area:
./scripts/git/undo_last.sh unstage src/file.py

# Fix a commit message (local only — don't use after pushing):
./scripts/git/undo_last.sh amend-message "fix: correct description"
```

Each operation creates a backup tag (`pre-undo-commit-*`) before acting.

---

## Committed a Secret or Local-Only File

SKILL.md Rule 3 (`CGW_LOCAL_FILES`) and the pre-commit hook only prevent this
*going forward* — if a secret or a local-only file already made it into a
commit (predates CGW, or the rule was bypassed), the recovery procedure
differs by whether it was pushed. See
[removing-sensitive-data.md](removing-sensitive-data.md) for the full
decision tree (rotate-first policy, `git rm --cached`, and the last-resort
history rewrite with its force-push implications). Do not attempt to just
`git rm -f` or edit history ad hoc — see that doc first.

---

## No Changes to Commit

`commit_enhanced.sh` checks for changes before committing. If no changes exist, it exits cleanly — not an error. Check with:

```bash
git diff --quiet && git diff --cached --quiet && echo "No changes"
```

---

## Lock File Auto-Recovery

CGW scripts automatically detect and remove stale `.git/index.lock` files left by crashed git processes. When auto-recovery fires you will see `[cgw-lock] Removing stale index.lock (age Xs)` in the script's output.

### How auto-recovery decides

| Step | Logic |
|---|---|
| 1. No lock file | Returns 0 immediately (common path). |
| 2. Op-state guard | Refuses if `.git/rebase-merge/`, `.git/rebase-apply/`, `MERGE_HEAD`, `CHERRY_PICK_HEAD`, `REVERT_HEAD`, or `BISECT_LOG` exists — an interactive git operation is in progress, removing the lock would corrupt it. |
| 3. Age check | Computes mtime. If `age >= CGW_INDEX_LOCK_MAX_AGE_SECONDS` (default 30s) → stale. |
| 4. Wait window | If fresh, polls for up to `CGW_INDEX_LOCK_WAIT_SECONDS` (default 10s). If lock clears → done. If lock ages past threshold during wait → remove. If still fresh → refuse (exit 1). |
| 5. Remove or refuse | If `CGW_AUTO_REMOVE_INDEX_LOCK=1` (default) → remove and log. If `0` → warn and exit 1. |

### Config variables

| Variable | Default | Purpose |
|---|---|---|
| `CGW_AUTO_REMOVE_INDEX_LOCK` | `1` | `0` = warn-only; `1` = auto-remove stale locks |
| `CGW_INDEX_LOCK_MAX_AGE_SECONDS` | `30` | Seconds after which a lock is considered stale |
| `CGW_INDEX_LOCK_WAIT_SECONDS` | `10` | Max seconds to poll for a fresh lock to clear |

### Known edge case: long-paused interactive rebase

If you run `git rebase -i` in a separate terminal and leave the editor open for more than `CGW_INDEX_LOCK_MAX_AGE_SECONDS` seconds **before** git has written the rebase-merge state directory (i.e. before the editor even appears), the lock might age past the threshold. To prevent any risk of interruption for long editing sessions:

```bash
# In .cgw.conf or environment — give up to 5 minutes
CGW_INDEX_LOCK_MAX_AGE_SECONDS=300
```

### Manual removal (when auto-recovery refuses)

Use the worktree-aware path — `.git/index.lock` is not always the correct path in git worktrees:

```bash
rm -f "$(git rev-parse --git-dir)/index.lock"
```

If the script still reports "lock held by another process", find and stop the other git session or wait for it to complete.

---

## CGW Not Found (Linked Worktree)

`scripts/git/` and `.githooks/` are commonly gitignored, so `git worktree add` — which only
checks out tracked content — leaves a linked worktree without them. Every CGW-installed hook
detects this and fails **closed** rather than silently skipping its check:

```text
ERROR [pre-commit]: CGW not found at <path>/scripts/git/_common.sh
  Re-run scripts/git/configure.sh, or bypass once with --no-verify.
```

(`pre-push` and `pre-rebase` print the equivalent, with their own hook name.)

Hooks already try the main worktree's copy of `scripts/git` first (`git worktree list
--porcelain`'s first entry) before failing — this error means even that fallback came up
empty, e.g. because the worktree's `.cgw.conf`/tooling was never linked at all.

**Fix — link the current worktree's tooling to the main worktree's:**

`scripts/git/worktree_manage.sh` isn't reachable from inside this worktree (that's the whole
problem), so invoke the main worktree's copy by path — `git worktree list --porcelain`'s first
entry is always the main worktree:

```bash
"$(git worktree list --porcelain | head -1 | cut -d' ' -f2-)/scripts/git/worktree_manage.sh" link
```

This writes a `scripts/git/` directory of shims that forward to the main worktree's scripts, so
`./scripts/git/<script>.sh` resolves locally without duplicating files. It's safe to re-run
(idempotent), replaces a legacy link from an older CGW version, and refuses to overwrite a real
directory it didn't create, or a link that doesn't resolve to the main worktree.

**If the main checkout's `scripts/git` / `.githooks` were emptied** (typically by a raw
`git worktree remove` following a legacy Windows junction): nothing tracked is lost, but the
gitignored tooling is gone. Re-run `install.cmd` (or `cgw-batch-install.cmd`) from the CGW
source repo; `.cgw.conf` is not touched. Then use `worktree_manage.sh remove --execute --non-interactive`
for worktrees from now on. Worktrees created via
`worktree_manage.sh add` are linked automatically; this is only needed for worktrees created
directly with `git worktree add`, or ones set up before this feature existed.

**Do not reach for `--no-verify`** as the fix — it's a one-time bypass, not a solution; the
next commit or push in that worktree will fail the same way.

---

## Log Files

All scripts write to `logs/` directory (excluded from commits), or to `CGW_LOG_DIR` when it is set:

| Script | Log Pattern |
|--------|-------------|
| `commit_enhanced.sh` | `logs/commit_enhanced_YYYYMMDD_HHMMSS.log` |
| `check_lint.sh` | `logs/check_lint_YYYYMMDD_HHMMSS.log` |
| `fix_lint.sh` | `logs/fix_lint_YYYYMMDD_HHMMSS.log` |
| `merge_with_validation.sh` | `logs/merge_with_validation_YYYYMMDD_HHMMSS.log` |
| `rollback_merge.sh` | `logs/rollback_merge_YYYYMMDD_HHMMSS.log` |
| `cherry_pick_commits.sh` | `logs/cherry_pick_commits_YYYYMMDD_HHMMSS.log` |
| `merge_docs.sh` | `logs/merge_docs_YYYYMMDD_HHMMSS.log` |
| `validate_branches.sh` | `logs/validate_branches_YYYYMMDD_HHMMSS.log` |
| `push_validated.sh` | `logs/push_validated_YYYYMMDD_HHMMSS.log` |
| `sync_branches.sh` | `logs/sync_branches_YYYYMMDD_HHMMSS.log` |
| `create_pr.sh` | `logs/create_pr_YYYYMMDD_HHMMSS.log` |
| `install_hooks.sh` | `logs/install_hooks_YYYYMMDD_HHMMSS.log` |
| `bisect_helper.sh` | `logs/bisect_helper_YYYYMMDD_HHMMSS.log` |
| `rebase_safe.sh` | `logs/rebase_safe_YYYYMMDD_HHMMSS.log` |
| `undo_last.sh` | `logs/undo_last_YYYYMMDD_HHMMSS.log` |
