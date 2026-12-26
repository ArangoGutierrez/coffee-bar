#!/bin/bash
# Copyright 2026 Carlos Eduardo Arango Gutierrez
# SPDX-License-Identifier: Apache-2.0
#
# Whether every test run in the log of `swift test` finished and passed.
#
#   scripts/check-test-log.sh LOG
#
# The exit code of `swift test` does not say that. A test that ends its process
# with code 0 ends its whole bundle, the tests after it never run, and
# `swift test` exits 0. Then a run has a first line and no last one.
#
# The number of runs is not fixed: a toolchain can put every bundle into one.
set -euo pipefail

if [ $# -ne 1 ] || [ ! -r "$1" ]; then
    echo "usage: scripts/check-test-log.sh LOG" >&2
    exit 2
fi
LOG="$1"

die() { echo "error: $*" >&2; exit 1; }
count() { LC_ALL=C grep -cE "$1" "${LOG}" || true; }

# One symbol comes before each of these lines. What a test prints is indented or
# has more in front of it.
RUN='^[^ ]+ +Test run with'
IN='( in [0-9]+ suites?)?'

started="$(count '^[^ ]+ +Test run started\.$')"
passed="$(count "${RUN} [0-9]+ tests?${IN} passed after [0-9]")"
failed="$(count "${RUN} [0-9]+ tests?${IN} failed after [0-9]")"
empty="$(count "${RUN} 0 tests${IN} passed after [0-9]")"

[ "${failed}" -eq 0 ] || die "a test run failed"
[ "${started}" -gt 0 ] || die "no test run in this log"
[ "${started}" -eq "${passed}" ] \
    || die "${started} test runs started and ${passed} finished. A test ended its process."
[ "${empty}" -eq 0 ] || die "a test run had no tests"

if [ "${passed}" -eq 1 ]; then
    echo "1 test run, finished and passed"
else
    echo "${passed} test runs, all finished and passed"
fi
