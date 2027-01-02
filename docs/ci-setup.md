# CI & Code Quality

## GitHub Actions

Four workflows are included in `.github/workflows/` (configured with immutable commit-SHA action pins and least-privilege token permissions):

| Workflow | Trigger | Checks |
|----------|---------|--------|
| `branch-protection.yml` | Push/PR to `development`, `main` | Parallel gates: local-only file detection & `.gitattributes` & Bats skip-count ratchet (`validate`), and on the `core` and `fast` test jobs a ratchet of the tests that skip at run time (`tests/check_runtime_skips.sh` against `tests/runtime_skips/<batch>.txt`); ShellCheck, shfmt format (blocking), `actionlint` & `zizmor` workflow lint, snippet lint & command verification (`lint`); 5-leg test matrix on `ubuntu-latest` (`core` = `tests/unit/`, `fast` = the other integration files, run as three shards (`CGW_TEST_SHARD=k/n`), `slow-changed` = a slow file only when it or the script it covers changed); aggregate required status check (`all-gates-green`). |
| `docs-validation.yml` | Push to `development`/`main` or a PR that changes `*.md` files (except `CLAUDE.md`, `MEMORY.md`) | Markdown linting (`markdownlint-cli2`, blocking), spelling of `README.md`, `skill/`, `command/` (`typos`, blocking), broken link validation (`lychee`, advisory). |
| `nightly.yml` | Scheduled (monthly, 1st at 03:00 UTC) / manual dispatch | Slow test files on `ubuntu-latest` (`--slow`) and the full suite on `windows-latest` (`--all`), complete documentation link audit, and tooling/snippet drift canary. The schedule tests `main` and `development`; a manual run tests the branch it is started on. GitHub takes the schedule from this file on the default branch. |
| `release.yml` | Tag push matching `v*` | Creates GitHub Release with auto-generated notes and source archives with scoped `contents: write`. |
| `.github/dependabot.yml` | Scheduled monthly | Automated dependency and commit-SHA updates for GitHub Actions. |

### Pipeline conventions

- **Pinned tooling.** ShellCheck, shfmt, `actionlint` and bats-core are installed by the local
  composite action `.github/actions/setup-shell-tools/action.yml`. Each download is checked
  against a `sha256` in that file (bats-core against its tag's commit SHA), so bumping a tool
  means editing one version and one checksum there. `zizmor` is pinned to an exact version in
  `branch-protection.yml`. The nightly `tooling-drift` job deliberately uses the distro's
  unpinned ShellCheck as a drift canary for the pinned one.
- **Timeouts.** Every job sets `timeout-minutes` (2-15 for the PR gate, 120 for the nightly full
  suite) instead of GitHub's 360-minute default. Tighten a value to about 3x the observed p95.
- **Concurrency.** `branch-protection.yml` and `docs-validation.yml` cancel superseded
  *pull-request* runs only, so every push to `development`/`main` gets a verdict. `release.yml`
  and `nightly.yml` never cancel an in-flight run.
- **Credentials.** Every `actions/checkout` sets `persist-credentials: false`; no job pushes.
- **Windows.** Windows is tested only by the monthly nightly (`--all`, 120-minute timeout). A
  trial Windows `fast` leg on PRs ran 20+ minutes (budget: 5) and exposed Windows-only failures
  in `run_tests_gate.bats` and `typecheck.bats`, so it was kept out of the PR gate.

### Required check on `main`

Require only the single `all-gates-green` job in branch protection, never individual matrix
legs, which are renamed whenever the matrix changes. A ruleset on `main` requires it, with
repository admins allowed to bypass so local merge-and-push promotion keeps working; a pushed
admin merge is then covered by the `push: [main]` run instead of a pre-merge check.

---

## CI Verification Gate

CGW doesn't stop at "push succeeded" — every push it performs (direct push, a merge's
target push, a PR, or a tagged release) is followed by `scripts/git/verify_ci.sh`, which
resolves the pushed commit from the remote, waits for the GitHub Actions runs it triggered to
register and finish, and prints one verdict:

```bash
./scripts/git/verify_ci.sh --branch development   # CI: green <sha> (0) / CI: red <workflow> <url>, CI: note <job>: <message> (1)
./scripts/git/verify_ci.sh --pr 42 --sha <sha>    # CI: unverified -- <reason> (2) / CI: not applicable (3)
```

Exit `3` is the silent no-op case (no `gh` CLI, no auth, no GitHub remote, no active workflow,
no active workflow that runs on a push to the branch, or `CGW_CI_VERIFY=0`). Agents fix-and-retry on exit `1` and report exit `2` as unverified
rather than green — the procedure is in
[`skill/references/ci-verification.md`](../skill/references/ci-verification.md).

Knobs (`.cgw.conf` or environment — see [`configuration.md`](configuration.md)):
`CGW_CI_VERIFY` (`0` disables the gate), `CGW_CI_TIMEOUT_SECONDS` (`--timeout`),
`CGW_CI_POLL_INTERVAL` (`--poll`), `CGW_CI_REQUIRED_WORKFLOWS` (comma-separated), and the
agent-facing `CGW_CI_MAX_FIX_ROUNDS`.

---

## Local Tool Installation

Install the tools used by CI locally to catch issues before pushing:

```bash
# macOS
brew install shellcheck shfmt

# Ubuntu/Debian
sudo apt-get install shellcheck
# shfmt: https://github.com/mvdan/sh/releases

# Windows (scoop)
scoop install shellcheck shfmt
```

**Run checks locally:**

```bash
# ShellCheck (static analysis)
shellcheck -x --source-path=scripts/git scripts/git/*.sh

# shfmt (format check)
shfmt -d -i 2 -ci scripts/ hooks/

# shfmt (auto-fix)
shfmt -w -i 2 -ci scripts/ hooks/

# Bats tests
bats tests/unit/
bats tests/integration/
bats tests/unit/ && bats tests/integration/   # full suite

# Or via the parallel runner (recommended locally):
tests/run.sh                                  # core + fast, parallel (skips the slow files); what every push runs
tests/run.sh --all                            # full suite (core + fast + slow)
tests/run.sh --slow                           # slow batch only; what the monthly nightly runs on Ubuntu
```

Test prerequisites: `bats-core` v1.13.0, `bats-support` v0.3.0, `bats-assert` v2.2.4. A git identity must be configured (`git config user.email` / `user.name`).

The suite is about 1,500 Bats tests across `tests/unit/` and `tests/integration/`. `tests/run.sh`'s
default run is **core + fast**: all of `tests/unit/` and `tests/integration/` except the five files in
`CGW_SLOW_FILES` (in `tests/run.sh`; 257 tests). Every push and PR runs core and fast, as the `core`
leg and three `fast` legs: `CGW_TEST_SHARD=k/n` makes `tests/run.sh` keep shard k of n, handing files
out by `@test` count, and each fast leg runs one shard (about 350 tests). The slow files run in two places: the monthly `nightly.yml` (`--slow`), and the
`slow-changed` leg, which runs a slow file only when the file itself, `tests/run.sh`, `tests/helpers/`,
or a script it covers is in the diff (`--slow-changed`, with the paths in `CGW_CHANGED_FILES`). The
diff base is the PR base on `pull_request` and the previous head on `push`; when no usable base exists
(a new branch, a force-push whose old head is gone, `workflow_dispatch`), the leg runs every slow file.
A file trigger must equal the changed path, and a trigger ending in `/` matches a directory. Use
`--all` (or `CGW_RUN_SLOW=1` on a bare run) for everything, and `--slow` for the slow batch only. A mode
flag always wins: `CI` no longer widens the run. `CGW_TEST_LIST=1` prints the selected files and exits.
`CGW_TEST_TIMINGS=1` prints the slowest files and `CGW_TEST_JOBS=N` overrides the core count. CI runs
native `bats --jobs`, which parallelises inside a file, so the `CGW_TEST_TIMINGS=1` file-seconds (one
process per file) do not predict a CI leg: retune from the test count and a CI leg time. Naming a file
or directory explicitly, with no mode flag (e.g. `tests/run.sh tests/unit/common.bats`), bypasses the gate.
