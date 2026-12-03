# A guardrail retire never changes a tracked file

**Status**: accepted (2026-11-28, refines the retire added in PR #104)

## Context

`configure.sh` retires a project's guardrail install when a machine-wide guardrail supersedes it:
the `git-guardrail` mod for Claude Code, the Python git guardrail for Antigravity. The retire stops
`sync_cgw_tooling.sh` from putting the shell hook back on every run on such a machine.

"Superseded" is a fact about one machine. But the retire edits and deletes project files, and
`sync_cgw_tooling.sh` commits every changed path. `.claude/` is local-only by default, so its
changes stay out of the commit. `.agents/` is not local-only, and CGW does not add it to
`.gitignore`. In a project that tracks `.agents/hooks/` and `.agents/hooks.json`, one sync on a
superseded machine committed the retire, and every teammate without the Python guardrail lost the
Antigravity hook. The docs said "Machines without the Python guardrail keep the shell hook", which
was then false.

## Decision

- A retire never changes a file that git tracks (staged files count as tracked).
- The rule is all or nothing per install. When any part of an install is tracked (registration
  file, adapter, `.cmd` runner, `_guardrail_core.sh`), the whole install is kept, and
  `configure.sh` prints one note that names the tracked files.
- A kept tracked install is maintained as if nothing superseded it: `configure.sh` installs and
  refreshes it (ADR-0006), so the sync commit carries updates to the team. On the superseded
  machine, both guardrails run in that project. They give the same verdicts.
- The rule applies to both harnesses. It is checked on every run, so a project that starts to
  track its install later is kept from that run on.
- A tracked `.cmd` that differs from the stock CGW runner is project-owned, not a part of the
  install (amended 2026-11-28). claude-dotfiles tracks its own `.cmd` shim, which calls the Python
  guardrail. A run from before the retire left an untracked `.agents/hooks.json` there, and the
  tracked shim then kept that leftover install: every sync put the shell hook back. Now the
  untracked parts are retired. The tracked shim stays unchanged, as every tracked file does.

## Considered and rejected

- **Retire everything and document it.** One guardrail per machine, but a change on one machine
  removes the hook for the whole team.
- **Per-file retire.** Skipping only the tracked files can leave a registration whose script is
  gone on this machine, or a script that nothing registers.
- **Freeze a tracked install on superseded machines.** No retire and no refresh. The team copy then
  gets updates only from a machine without the machine-wide guardrail, and it goes stale.
- **Ask on each run.** `sync_cgw_tooling.sh` runs non-interactively, so it needs a default anyway.
