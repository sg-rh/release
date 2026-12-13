#!/usr/bin/env bash
# Pull the functions under test out of the step script into functions.sh, so
# the tests exercise the real code rather than a copy that can drift.
set -euo pipefail

SRC="${1:-/Users/sgill/lpt/release/ci-operator/step-registry/interop-tests/openshift-virtualization-upgrade-prep/interop-tests-openshift-virtualization-upgrade-prep-commands.sh}"
OUT="$(cd "$(dirname "$0")" && pwd)/functions.sh"

start="$(grep -n '^Hpp__RetryRead() {' "${SRC}" | cut -d: -f1)"
end="$(grep -n '^# Wait for HCO to report Available' "${SRC}" | cut -d: -f1)"
[[ -n "${start}" && -n "${end}" ]] || { echo "could not locate the Hpp__ block in ${SRC}" >&2; exit 1; }

{
    sed -n "$(grep -n '^Retry() {' "${SRC}" | cut -d: -f1),/^}/p" "${SRC}"
    sed -n "${start},$(( end - 2 ))p" "${SRC}"
} > "${OUT}"

bash -n "${OUT}"
printf 'extracted %s lines from %s\n' "$(wc -l < "${OUT}" | tr -d ' ')" "${SRC}"
