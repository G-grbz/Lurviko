#!/usr/bin/env bash
# Debian/Qt 6.8 coverage. Run as an unprivileged user after building.
set -euo pipefail
exec python3 "$(dirname "${BASH_SOURCE[0]}")/run-ci-tests.py" --platform debian "$@"
