#!/usr/bin/env bash
# Complete Arch/current Qt suite. Options can select suites and concurrency.
set -euo pipefail
exec python3 "$(dirname "${BASH_SOURCE[0]}")/run-ci-tests.py" --platform arch "$@"
