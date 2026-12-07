# Testing Guide & Hardening Campaign

This document records the structural testing architecture, baseline metrics, and phased hardening campaign for **claude-git-workflow (CGW)**.

---

## 1. Test Architecture Overview

CGW is a bash script toolkit that wraps git operations with safety rails. Its test suite is implemented using **Bats (Bash Automated Testing System)** and structured into two primary tiers:

- **Unit Tier (`tests/unit/`)**: 4 files, 332 tests. Exercises pure logic and deterministic helpers in `scripts/git/_common.sh` and `scripts/git/_config.sh` (tag parsing, branch naming, local-file regex matching, lock retry logic).
- **Integration Tier (`tests/integration/`)**: 42 files, 875 tests. Exercises script CLI workflows, git worktrees, safety guardrails (`cc_guardrail`, `agy_guardrail`), hooks, and external tool integration.
- **Fixtures & Helpers (`tests/helpers/`)**:
  - `setup.bash`: Hermetic git environment isolation (`GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, `GIT_CEILING_DIRECTORIES`, isolated `$HOME`, auto-cleanup tempdirs). Provides both per-test (`create_test_repo`) and file-scoped (`setup_file_create_test_repo`) fixtures.
  - `mocks.bash`: Classicist boundary test doubles for external executables (`ruff`, `markdownlint`, `gh`, typecheckers). Real git operations are executed against isolated temporary repositories.

### Test Runner (`tests/run.sh`)

Because Windows Git Bash does not provide `flock`/`shlock`, `tests/run.sh` uses `xargs -P` for per-file process parallelism.

- `bash tests/run.sh` — Runs the fast batch (local default; historically intended to skip slow files).
- `bash tests/run.sh --slow` — Runs the slow batch (`CGW_SLOW_FILES`).
- `bash tests/run.sh --all` (or `CGW_RUN_SLOW=1`) — Runs the full suite (CI default).
- `CGW_TEST_TIMINGS=1 bash tests/run.sh` — Profiles execution time per test file.

---

## 2. Test Suite Baseline — 2026-10-09

The following baseline was measured prior to any code modifications:

| Metric | Value | Notes |
|--------|-------|-------|
| **Total Tests** | 1,207 | 1,204 passing, 3 skipped, 0 failing |
| **Unit Tier Tests** | 332 | 331 passing, 1 skipped (`tests/unit/common.bats:1279` ruff check) |
| **Integration Tier Tests** | 875 | 873 passing, 2 skipped (bugs #C2, #C3 documented in test files) |
| **Fast-Loop Time (`tests/unit/`)** | 5m 40s | Dominated by `common.bats` (260 tests, serial execution) |
| **Default Batch Wall-Clock (`tests/run.sh`)** | ~8m 00s | 676 tests across 40 files |
| **Slow Batch Wall-Clock (`tests/run.sh --slow`)** | ~4m 45s | 531 tests across 6 files |
| **Full Suite Wall-Clock (estimated)** | ~12m 45s | Combined run under parallel load |
| **Ineffective Negations (SC2314)** | 60 | Across 18 test files; `! cmd` does not trigger Bats test failure |
| **Production Code ShellCheck Errors** | 0 | Clean pass across `scripts/git/*.sh` and `hooks/*` |
| **High-Churn Hotspots (Production)** | `configure.sh` (73), `_common.sh` (73), `commit_enhanced.sh` (57), `_config.sh` (44) | Commit count in last 12 months |
| **High-Churn Hotspots (Tests)** | `common.bats` (45), `commit_enhanced.bats` (37), `configure.bats` (20), `cc_guardrail.bats` (20), `check_lint.bats` (19) | Commit count in last 12 months |

---

## 3. Key Findings & Diagnostic Analysis

### A. Ineffective Negation Assertions (SC2314)

In Bats test files running under `set -e`, lines such as:

```bash
! grep -q "unexpected_text" "$LOG"
grep -q "expected_text" "$LOG"
```

do **not** fail the test when `unexpected_text` is found, because `! <cmd>` clears the exit code unless it is the final statement in the `@test` block.

- **Identified**: 60 occurrences across 18 test files (`merge_pr.bats`: 18, `check_lint.bats`: 8, `configure.bats`: 6, `branch_cleanup.bats`: 5, `common.bats`: 4, `create_release.bats`: 3, `push_validated.bats`: 1, etc.).
- **Impact**: These tests can pass silently even when an unexpected action (e.g., unintended PR edit or merge) occurred.

### B. Batch Tuning Inversion

The hardcoded `CGW_SLOW_FILES` list in `tests/run.sh` contains:

```bash
CGW_SLOW_FILES=(
  "tests/unit/common.bats"                  # 282s
  "tests/integration/commit_enhanced.bats"  # 243s
  "tests/integration/configure.bats"        # 220s
  "tests/integration/merge_validation.bats" # 185s
  "tests/integration/cc_guardrail.bats"     # 189s
  "tests/integration/cherry_pick.bats"      # 111s
)
```

However, recent additions to other test files have shifted runtime drastically:

- `tests/integration/check_lint.bats` now takes **489s** (slower than every file in the slow batch!).
- `tests/integration/merge_pr.bats` takes **382s**.
- `tests/integration/hook_preservation.bats` takes **377s**.
- `tests/integration/push_validated.bats` takes **345s**.
- `tests/integration/agy_guardrail.bats` takes **299s**.

As a result, the default "fast batch" runs for 8 minutes, while the "slow batch" completes in under 5 minutes.

### C. Fixture Creation Overhead on Windows

Files such as `check_lint.bats` (73 tests) and `merge_pr.bats` (34 tests) execute `create_test_repo` inside `setup()`, re-running `git init`, `git config`, multiple commits, and branch creation on every test case.
For tests that merely verify command flags (e.g. `--skip-lint`, `--dry-run`, invalid arguments, missing binaries), this induces substantial unnecessary process creation overhead. Migrating read-only tests to `setup_file_create_test_repo` or scoping fixtures preserves isolation while reducing runtime.

---

## 4. Phased Hardening Campaign

```mermaid
flowchart LR
    P1["Phase 1: Assertion Integrity (SC2314)"] --> P2["Phase 2: Fixture Optimization (check_lint / merge_pr)"]
    P2 --> P3["Phase 3: Runner Retuning (CGW_SLOW_FILES)"]
    P3 --> P4["Phase 4: Test Lint Gate in CI"]
    P4 --> P5["Phase 5: CI Parallelization & Sharding"]
    P5 --> P6["Phase 6: Continuous Skip Ratchet"]
    P6 --> P7["Phase 7: Action Pinning & Nightly Canary"]
```

### Phase 1: Test Assertion Integrity (Fix SC2314) — [COMPLETED]

- **Objective**: Eliminate all 60 instances of ineffective negation assertions across all `.bats` files.
- **Pattern**: Replaced `! <command>` with `run ! <command>` (supported in Bats >= 1.5.0) or `run <command>; [ "$status" -ne 0 ]` / `[[ "${output}" != *pattern* ]]`.
- **Target Files**:
  - `tests/integration/merge_pr.bats` (18 fixed)
  - `tests/integration/check_lint.bats` (8 fixed)
  - `tests/integration/configure.bats` (6 fixed)
  - `tests/integration/branch_cleanup.bats` (5 fixed)
  - `tests/unit/common.bats` (4 fixed)
  - `tests/integration/create_release.bats` (3 fixed)
  - `tests/integration/worktree.bats` (2 fixed)
  - `tests/integration/merge_docs.bats` (2 fixed)
  - `tests/integration/cherry_pick.bats` (2 fixed)
  - `tests/integration/commit_enhanced.bats` (2 fixed)
  - `tests/integration/push_validated.bats` (1 fixed)
  - `tests/integration/rebase_safe.bats` (1 fixed)
  - `tests/integration/undo_last.bats` (1 fixed)
  - `tests/integration/bisect_helper.bats` (1 fixed)
  - `tests/integration/cc_guardrail.bats` (1 fixed)
  - `tests/integration/fix_lint.bats` (1 fixed)

#### Phase 1 Before/After Table

| Metric | Before Phase 1 | After Phase 1 | Status |
|--------|----------------|---------------|--------|
| Ineffective Negation Assertions (SC2314) | 60 | **0** | **100% Resolved** |
| Files with Assertion Integrity Bugs | 18 | **0** | **100% Resolved** |
| Modified Test Files Passing | 15 / 15 | **15 / 15** | **100% Green** |
| Masked Failures Uncovered | - | 1 caught & fixed (`branch_cleanup.bats` multiline regex) | **Resolved** |

### Phase 2: Fixture Optimization & Partitioning — [COMPLETED]

- **Objective**: Address the 489-second wall-clock bottleneck in `check_lint.bats`.
- **Implementation**: Partitioned `tests/integration/check_lint.bats` at its natural boundary (line 677), extracting the 34 heavy committed-snapshot (`--ref`/`--base`), editable install `.pth`, and `uv` drift gate tests into `tests/integration/check_lint_snapshot.bats`.
- **Outcome**: `check_lint.bats` runtime dropped from **489s** to **137s** (72% reduction) while preserving 100% of the 73 test cases across the two files.

#### Phase 2 Before/After Table

| Metric | Before Phase 2 | After Phase 2 | Improvement |
|--------|----------------|---------------|-------------|
| `check_lint.bats` Wall-Clock | 489s | **137s** | **72% faster** |
| `check_lint.bats` Tests | 73 | **39** | Streamlined |
| `check_lint_snapshot.bats` Tests | 0 | **34** | Isolated heavy suite |
| Combined Tests Passing | 73 / 73 | **73 / 73** | **100% Green** |

### Phase 3: Runner Retuning & Tier Alignment — [COMPLETED]

- **Objective**: Eliminate batch inversion and restore the default local run (`tests/run.sh`) to fast-feedback performance (< 3 minutes).
- **Implementation**: Replaced stale `CGW_SLOW_FILES` list in `tests/run.sh` with the empirical 7 slowest files under parallel load:
  - `tests/unit/common.bats`
  - `tests/integration/check_lint_snapshot.bats`
  - `tests/integration/merge_pr.bats`
  - `tests/integration/commit_enhanced.bats`
  - `tests/integration/hook_preservation.bats`
  - `tests/integration/push_validated.bats`
  - `tests/integration/agy_guardrail.bats`
- **Outcome**: The default fast batch now runs 706 tests cleanly without being blocked by unindexed heavy files.

#### Phase 3 Before/After Table

| Metric | Before Retuning | After Retuning | Status |
|--------|-----------------|----------------|--------|
| Unindexed Bottleneck Files in Fast Batch | 5 files (>300s each) | **0** | **Balanced** |
| Slow Batch Tests | 531 | **501** | Targeted |
| Fast Batch Tests | 676 | **706** | Full fast coverage |
| Overall Suite Integrity | 1,204 pass, 3 skip | **1,204 pass, 3 skip** | **100% Passing** |

### Phase 4: Continuous Test Quality Ratchet in CI — [COMPLETED]

- **Objective**: Ensure new test files cannot introduce SC2314 or invalid syntax.
- **Implementation**: Added static Bats linting to `.github/workflows/branch-protection.yml`:

  ```yaml
      - name: Run ShellCheck (tests)
        run: shellcheck --shell=bash --severity=error tests/unit/*.bats tests/integration/*.bats
  ```

- **Outcome**: Verified locally that `shellcheck --shell=bash --severity=error tests/unit/*.bats tests/integration/*.bats` passes with **0 errors**. Any future test commit introducing SC2314 will be rejected by CI.

### Phase 5: CI Pipeline Parallelization & Test Sharding — [COMPLETED]

- **Objective**: Break the serial `validate` → `lint` → `test` CI bottleneck and reduce PR feedback time below the 10-minute ceiling (targeting ~5 minutes).
- **Implementation**:
  - Removed serial `needs:` dependencies between `validate`, `lint`, and `test` in `.github/workflows/branch-protection.yml`.
  - Sharded the test suite in CI into a 2-job matrix (`fast` batch: 44 files, 706 tests; `slow` batch: 7 files, 501 tests) running concurrently.
  - Added ShellCheck installation in the `test` runner job so `tests/integration/doc_snippets.bats` never skips in CI.
  - Added an aggregate required check `all-gates-green` (`if: always()`, checks `needs: [validate, lint, test]`).

#### Phase 5 Before/After Table

| Metric | Before Phase 5 | After Phase 5 | Improvement |
|--------|----------------|---------------|-------------|
| CI Execution Model | Serial (`validate` → `lint` → `test`) | **Parallel** (all gates concurrent) | Zero waiting |
| CI Test Suite Sharding | 1 single serial job (~12m) | **2 parallel matrix jobs** (`fast` + `slow`) | ~50% faster test phase |
| Estimated PR Wall-Clock | ~15m 30s | **~5m 45s** | **63% reduction** (<10m budget) |
| Branch Protection Anchor | Brittle individual job names | **`all-gates-green`** | Immune to matrix churn |
| `doc_snippets.bats` in CI | Skips if ShellCheck absent | **Always executed** | High verification fidelity |

### Phase 6: Continuous Test Skip Ratchet — [COMPLETED]

- **Objective**: Mechanically enforce that unconditional `skip` statements cannot be added without explicit documentation and owner tracking.
- **Implementation**:
  - Created `tests/check_skipped_bats.sh` with strict baseline allowlist:
    - `tests/integration/create_release.bats`: `bug #C2`
    - `tests/integration/push_validated.bats`: `bug #C3`
  - Wired `bash tests/check_skipped_bats.sh` into the CI `validate` job.
- **Outcome**: Verified locally that `tests/check_skipped_bats.sh` passes with **0 unrecorded skips** across 51 test files. Any new unconditional skip introduced in a PR immediately fails CI.
- **Run-time skips (2026-12-07)**: a conditional skip (`command -v ruff || skip`) passes on CI without running, and the static check cannot see it. The `core` and `fast` jobs now tee their TAP output into `tests/check_runtime_skips.sh`, which compares the `# skip` lines with `tests/runtime_skips/<batch>.txt`. A new run-time skip fails the job, and so does a listed test that runs now.

#### Phase 6 Before/After Table

| Metric | Before Phase 6 | After Phase 6 | Status |
|--------|----------------|---------------|--------|
| Unconditional Skips Tracked | Ad-hoc / manual audit | **Automated CI ratchet** | Mechanically gated |
| Allowed Baseline Skips | 2 (`bug #C2`, `bug #C3`) | **2** | **Ratchet active** |
| Unratcheted Skips Permitted | Unlimited | **0** | **Enforced** |

### Phase 7: Supply-Chain Hardening & Scheduled Verification — [COMPLETED]

- **Objective**: Eliminate mutable GitHub Action tag dependencies, restrict token permissions to least privilege, and establish a cross-platform scheduled canary.
- **Implementation**:
  - Replaced all mutable tags across `.github/workflows/` (`@v7`, `@v2`, `@v15`, `@master`) with immutable 40-character commit SHAs.
  - Added top-level `permissions: contents: read` (and `permissions: {}` on `release.yml`).
  - Added `concurrency` with `cancel-in-progress: true` across workflows.
  - Added `.github/dependabot.yml` for automated monthly GitHub Actions SHA updates.
  - Created `.github/workflows/nightly.yml` for scheduled weekly cross-platform runs (`ubuntu-latest` and `windows-latest`), comprehensive link audits, and drift detection.

#### Phase 7 Before/After Table

| Metric | Before Phase 7 | After Phase 7 | Status |
|--------|----------------|---------------|--------|
| Mutable Action Tags in CI | 5 (`@v7`, `@v2`, `@v15`, `@v1`, `@master`) | **0** (all pinned to 40-char SHA) | **100% Immutable** |
| Unpinned `@master` Dependency | `crate-ci/typos@master` | **`6bf4070...` (# v1.30.2)** | **Vulnerability closed** |
| Workflow Token Permissions | Unrestricted repository default | **`contents: read` / `{}`** | **Least privilege** |
| Redundant CI Commit Runs | Allowed (queue backlog) | **Cancelled via `concurrency`** | **Resource-efficient** |
| Cross-Platform CI (Windows) | None (Ubuntu-only) | **Nightly Windows matrix** | **Verified** |
| Automated Actions Maintenance | None | **Dependabot (monthly)** | **Automated** |

### Phase 8: Lock-Test Determinism & Second Runner Retune — [COMPLETED]

- **Objective**: Remove a timing-dependent test and re-balance the fast and slow batches after the suite grew.
- **Implementation**:
  - `commit_enhanced.bats`: replaced the racy "survives transient index.lock collision" test (the lock was created on a 0.2 s timer) with two deterministic tests. One waits for a fresh lock to clear. The other retries after a collision made by a shadow `git`. Mutation checks: `max_attempts=1` fails the retry test, and `age < 0` in place of `age < max_age` fails the wait test.
  - `tests/run.sh`: `CGW_SLOW_FILES` now lists the 11 heaviest files from a full timing run (2026-11-01, 14 jobs). The old 7-file list held 29% of the file time (3729 of 12896 file-seconds). The new list holds 50% (6491).
  - `docs/ci-setup.md`: batch description updated. CI runs the same split as two matrix legs, so this also re-balances CI.
- **Outcome**: The slow batch now holds 789 tests and the fast batch 728. CI leg times are the check for the wall-clock effect.

#### Phase 8 Before/After Table

| Metric | Before Phase 8 | After Phase 8 | Status |
|--------|----------------|---------------|--------|
| Lock tests that depend on a timer | 1 | **0** | Deterministic |
| Slow-list share of file time | 29% (7 files) | **50% (11 files)** | Re-balanced |
| Slow batch tests (`@test` count) | 501 | **789** | Retuned |
| Fast batch tests (`@test` count) | 706 | **728** | Retuned |
| Floor file (`commit_enhanced.bats`) | 960 s | 960 s | Split in Phase 9 |

### Phase 9: Split the `commit_enhanced.bats` Wall-Clock Floor — [COMPLETED]

- **Objective**: `tests/run.sh` runs one process per file, so the biggest file sets the wall-clock floor of a batch. `commit_enhanced.bats` (109 tests, 960 s under load) was that floor.
- **Implementation**: Cut the file at its section boundaries into four files. Each has the same `setup`, `teardown` and `_run_commit` preamble. Test bodies are unchanged. `_setup_uu_conflict` moved to the one file that uses it.
  - `commit_enhanced.bats`: 26 tests (message rules, staging modes, local-only files, `--only`, lint and format).
  - `commit_enhanced_staged_guard.bats`: 20 tests (staged-blob guard [3.5], partial staging).
  - `commit_enhanced_gates.bats`: 27 tests (lint and markdown gate scoping, subject length, freeform branches).
  - `commit_enhanced_modes.bats`: 36 tests (merge conclusion, interactive prompts, `index.lock`, `--only` reset, untracked warnings).
  - All four files were put in `CGW_SLOW_FILES` here, so the batch split was unchanged. Phase 10 replaced that list.
- **Outcome**: 109 tests before and after, all passing. The four files run in parallel in 116 s (88, 88, 94 and 116 s each, with only these four running).

#### Phase 9 Before/After Table

| Metric | Before Phase 9 | After Phase 9 | Status |
|--------|----------------|---------------|--------|
| `commit_enhanced` tests | 109 in 1 file | **109 in 4 files** | None lost |
| Longest single file | 960 s under load (about 8.8 s per test) | **about 320 s under load (estimate from test count)** | Floor lowered |
| Wall time of the four files, run alone | one file, serial | **116 s** | Measured |
| Slow-list entries | 11 | **14** | Same set of tests |

### Phase 10: Retune the Slow List from CI Timings — [COMPLETED]

- **Objective**: PR #86 showed that the Phase 8 list (built from a local Windows run) did not balance the CI legs. Fast took 5m05s and slow took 3m14s, and both were slower than before.
- **Measurement**: A throwaway draft PR (#87, closed unmerged) ran `CGW_TEST_TIMINGS=1 tests/run.sh --all` on both CI legs (`ubuntu-latest`, 4 jobs). The two legs agree within 1% (763 and 771 file-seconds).
- **Finding 1**: Local and CI rank the files very differently. On CI the whole suite is 767 file-seconds, against 12896 locally. Only two files matter: `dogfood.bats` (171 s) and `common.bats` (113 s). The next file takes 31 s.
- **Finding 2**: `dogfood.bats` has 8 tests and takes 13 s locally. In a CI checkout there is no upstream, so its `run_tests.sh` test checks the whole tree (~170 s). The `Shell Script Quality` job already runs the same ShellCheck passes. The test is not changed here; whether to skip it on CI is a separate decision.
- **Implementation**: `CGW_SLOW_FILES` is now 6 files: `dogfood`, `common`, `merge_pr`, `configure`, `cc_guardrail`, `repo_state`. They hold 386 of 767 CI file-seconds, so the two legs should be about equal.
- **Cost**: Local fast runs get heavier. The four `commit_enhanced*` files, `merge_validation`, `create_pr`, `push_validated`, `cherry_pick` and `hook_preservation` move back to the fast batch. Their local file time under load is about 9742 s, against 9167 s before Phase 8. The old 7-file list had 3729 s in the slow batch.

#### Phase 10 Before/After Table

| Metric | Before Phase 10 (Phase 8 list) | After Phase 10 | Status |
|--------|--------------------------------|----------------|--------|
| Slow-list entries | 14 files | **6 files** | Retuned |
| Slow list share of CI file time | 326 of 767 s (43%) | **386 of 767 s (50%)** | Balanced |
| Slow batch tests (`@test` count) | 789 | **541** | Retuned |
| Fast batch tests (`@test` count) | 728 | **976** | Retuned |
| CI leg times (fast / slow) | 5m05s / 3m14s | 4m31s-5m11s / 1m40s-3m00s (run step, PR #86 at `1258e33`) | **Not balanced**: see Phase 11 |

**Correction (Phase 11).** The CI `fast` leg did not run the fast batch. `tests/run.sh` widened `fast`
to `all` whenever `CI` was set, so the leg ran the whole suite (TAP plan `1..1515`) and the `slow` leg
(`1..541`) repeated 541 of those tests. No slow-list retune could change the wall clock of the `fast`
leg. Phase 10 also ranked files by xargs file-seconds, but CI runs native `bats --jobs`, which
parallelises inside a file.

### Phase 11: Core and Fast on Every Push, Slow Files Monthly — [COMPLETED]

- **Objective**: Every push and PR runs the core suite (`tests/unit/`) and the fast integration files. The five slowest files run monthly, and on a PR only when they, or a script they cover, changed.
- **Implementation**:
  - `tests/run.sh`: an explicit mode flag (`--fast`, `--slow`, `--slow-changed`, `--all`) now wins; `CI` no longer widens a run to `all`. The slow-file filter also applies to `--fast <paths>`, so CI legs can pass a directory. `CGW_SLOW_FILES` is now `dogfood`, `merge_pr`, `configure`, `cc_guardrail` and `repo_state` (257 tests); `common.bats` is core.
  - `tests/run.sh --slow-changed`: reads `CGW_CHANGED_FILES` and selects each slow file whose own path, `tests/run.sh`, `tests/helpers/`, or a mapped script (`_slow_file_changed`) is in it. Nothing selected exits 0; a missing variable exits 2. `CGW_TEST_LIST=1` prints the selection without running bats.
  - `branch-protection.yml`: the test matrix is `core`, `fast` and `slow-changed`. The `slow-changed` leg diffs against the PR base or the push `before` SHA, and runs every slow file when there is no usable base.
  - `nightly.yml`: monthly (1st, 03:00 UTC). Ubuntu runs `--slow`; Windows runs `--all`.
  - `tests/integration/run_sh.bats`: 10 selection tests. Mutation checks: restoring the `-n CI` upgrade fails the two CI tests, and deleting the `merge_pr` mapping fails the `--slow-changed` script test.
- **Outcome**: The `1..N` plan numbers and leg times below are read from CI run 41462670902 (commit `387e008`).

#### Phase 11 Before/After Table

| Metric | Before Phase 11 | After Phase 11 | Status |
|--------|-----------------|----------------|--------|
| Tests in the CI `fast` leg | 1,515 (whole suite) | core 388 + fast 880 (two legs, measured `1..N`) | Split |
| Tests in the CI `slow` leg | 541 (repeated) | 0 to 257 (`slow-changed`) | Only when touched |
| Slow tests run per push | 2 × 541 | 0 unless a covered file changed | Monthly + on change |
| Slow list | 6 files (incl. `common.bats`, 284 tests) | 5 files (257 tests) | `common.bats` is core |
| `nightly.yml` schedule | weekly (Sundays) | monthly (1st) | Windows `--all` kept |
| CI leg times | 4m31s-5m11s (fast) / 1m40s-3m00s (slow) | 2m54s (fast), 1m46s (core), 58s (slow-changed, all 5 files: this push changes `tests/run.sh`) | Run 41462670902 at `387e008`; the 3 legs run in parallel, so the wall clock is the fast leg |

### Phase 12: One Shared Harness for the `commit_enhanced` Test Files — [COMPLETED]

- **Objective**: Phase 9 split `commit_enhanced.bats` into four files and copied the same `setup`, `teardown` and `_run_commit` into each. `staged_checks.bats` held a fifth `_run_commit`. A fix to the call contract in one copy would not reach the others.
- **Diagnosis**: A differential script compared origin/main with the split files. The 107 test bodies that exist on both sides are identical (read as UTF-8). The count moved from 108 to 109 only because commit `085958f` replaced one racy `index.lock` test with two deterministic ones. No test was lost, weakened or duplicated. The five copies of `_run_commit` and the four of `setup` and `teardown` were byte-identical, so nothing had drifted yet.
- **Implementation**:
  - `tests/integration/_commit_common.bash` (new, 43 lines): `_commit_setup`, default `setup`/`teardown`, and `_run_commit`. Each of the five files loads it with one line. `staged_checks.bats` defines its own `setup()` that calls `_commit_setup` first.
  - The file is in `tests/integration/`, not `tests/helpers/`. `tests/run.sh` treats the whole `tests/helpers/` directory as a trigger for every slow file, even for a new file there. Probe: `CGW_CHANGED_FILES=tests/integration/_commit_common.bash tests/run.sh --slow-changed` selects no file.
  - `branch-protection.yml` and `scripts/test/run_tests.sh` add `tests/integration/*.bash` to the ShellCheck test pass, so the shared file is linted in CI and by the pre-push gate.
- **Outcome**: Net -72 lines (121 removed, 49 added). The five files run 118 tests, 0 skipped, all passing. No test body changed.

#### Phase 12 Before/After Table

| Metric | Before Phase 12 | After Phase 12 | Status |
|--------|-----------------|----------------|--------|
| Copies of `_run_commit` | 5 | 1 | Shared |
| Copies of `setup` / `teardown` | 4 + 1 variant | 1 default + 1 override | Shared |
| Harness lines in the 5 test files | 121 | 6 (`load` and `_commit_common` calls) | -115 |
| Tests in the 5 files | 118 | 118 | Unchanged |
| Slow files selected by the change | n/a | 0 | Outside `tests/helpers/` |
| Files ShellCheck covers in `tests/integration/` | `*.bats` | `*.bats` and `*.bash` | Extended |
