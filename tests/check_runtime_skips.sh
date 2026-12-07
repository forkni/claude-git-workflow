#!/usr/bin/env bash
# tests/check_runtime_skips.sh - ratchet for Bats tests that skip at run time
# Usage: tests/check_runtime_skips.sh [--partial] <batch> <tap-file>
#
# A test that skips when a tool is missing (`command -v ruff || skip`) passes on CI without
# running, and the static ratchet (check_skipped_bats.sh) cannot see it. The branch-protection
# test jobs tee their TAP output; this compares its `# skip` lines with
# tests/runtime_skips/<batch>.txt (one test name per line, `#` comments). A test that newly
# skips fails the check, and so does a listed test that runs now: take it off the list.
# CGW_RUNTIME_SKIPS_DIR overrides the baseline folder, CGW_RUNTIME_SKIPS_TESTS_DIR the folder
# --partial searches for the listed test titles (both for the tests of this script).
# --partial checks one shard of a batch (CGW_TEST_SHARD in tests/run.sh).
#
# Exit: 0 match, 1 mismatch or unusable input, 2 usage.

set -uo pipefail

partial=0
if [[ "${1:-}" == "--partial" ]]; then
  partial=1
  shift
fi
if [[ $# -ne 2 ]]; then
  echo "Usage: $0 [--partial] <batch> <tap-file>" >&2
  exit 2
fi
batch="$1"
tap="$2"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dir="${CGW_RUNTIME_SKIPS_DIR:-${root}/tests/runtime_skips}"
baseline="${dir}/${batch}.txt"
# Where --partial looks for the listed test titles (overridden by the tests of this script).
tests_dir="${CGW_RUNTIME_SKIPS_TESTS_DIR:-${root}/tests}"
tag="[check_runtime_skips]"

if [[ ! -f "${baseline}" ]]; then
  echo "${tag} ERROR: no baseline for batch '${batch}' (${baseline})" >&2
  exit 1
fi
# A shard that got no files (tests/run.sh says so) has nothing to check.
if ((partial)) && grep -qE '^\[run\.sh\] shard [0-9]+/[0-9]+ has no files' "${tap}" 2>/dev/null &&
  ! grep -qE '^(not )?ok [0-9]+ ' "${tap}"; then
  echo "${tag} PASS: this shard of the ${batch} batch ran no files."
  exit 0
fi
# An empty or reformatted output would make every skip vanish and the check pass.
if ! grep -qE '^(not )?ok [0-9]+ ' "${tap}" 2>/dev/null; then
  echo "${tag} ERROR: no TAP result lines in ${tap}" >&2
  exit 1
fi

now="$(mktemp)"
base="$(mktemp)"
added="$(mktemp)"
gone="$(mktemp)"
ran="$(mktemp)"
trap 'rm -f "${now}" "${base}" "${added}" "${gone}" "${ran}"' EXIT
# Every test name in this output, skipped or not.
sed -nE 's/^(not )?ok [0-9]+ (.*)$/\2/p' "${tap}" | sed -E 's/ # skip.*$//' >"${ran}"
sed -nE 's/^ok [0-9]+ (.*) # skip.*/\1/p' "${tap}" | LC_ALL=C sort >"${now}"
{ grep -vE '^[[:space:]]*(#|$)' "${baseline}" || true; } | tr -d '\r' | LC_ALL=C sort >"${base}"

LC_ALL=C comm -23 "${now}" "${base}" >"${added}"
LC_ALL=C comm -13 "${now}" "${base}" >"${gone}"

fail=0
while IFS= read -r name; do
  [[ -z "${name}" ]] && continue
  reason="$(grep -F "ok " "${tap}" | grep -F " ${name} # skip" | head -1 | sed -E 's/.* # skip ?//')"
  echo "::error::New run-time skip in the ${batch} batch: ${name} (${reason:-no reason})" >&2
  fail=1
done <"${added}"
while IFS= read -r name; do
  [[ -z "${name}" ]] && continue
  # A shard runs part of the batch: a listed test that is not in its output is in another shard.
  if ((partial)) && ! grep -qxF -- "${name}" "${ran}"; then
    continue
  fi
  echo "::error::Listed in tests/runtime_skips/${batch}.txt but ran: ${name}. Remove the line." >&2
  fail=1
done <"${gone}"

# No shard sees a listed test that was renamed or deleted, so --partial checks that each listed
# name is still a test title somewhere under tests/.
if ((partial)); then
  while IFS= read -r name; do
    [[ -z "${name}" ]] && continue
    grep -rqF --include='*.bats' -- "@test \"${name}\"" "${tests_dir}" && continue
    echo "::error::Listed in tests/runtime_skips/${batch}.txt but no test has this name: ${name}. Remove or rename the line." >&2
    fail=1
  done <"${base}"
fi

count="$(grep -c . "${now}" || true)"
if [[ "${fail}" -ne 0 ]]; then
  echo "${tag} ERROR: run-time skips in the ${batch} batch do not match tests/runtime_skips/${batch}.txt." >&2
  echo "  Make the test run (install the tool on CI), or add the name with a comment saying why." >&2
  exit 1
fi
echo "${tag} PASS: ${count} run-time skip(s) in the ${batch} batch, all listed."
