#!/bin/bash
# tests/acceptance/perf.sh — standalone performance gate (NFR-06 / AC-06.P).
#
# The 1 GB fixture is intentionally not part of the default suite (NFR-06: "性能门槛单独脚本").
# Run this on a quiescent reference machine:
#
#   ./tests/acceptance/perf.sh
#   ORZIP=/path/to/orzip ./tests/acceptance/perf.sh
#
# Thresholds under test: list < 10 s, search < 15 s, peak RSS < 200 MB for a 1 GB zip.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
export ORZIP_PERF=1
exec "$SCRIPT_DIR/run-acceptance.sh" --only AC-06 --no-coverage "$@"
