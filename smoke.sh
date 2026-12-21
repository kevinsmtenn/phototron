#!/bin/bash
# End-to-end smoke check: runs the tests, builds and installs the app, opens it,
# and checks it is still running after a while without leaving a crash report.
#   bash smoke.sh           wait 15 seconds
#   bash smoke.sh 60        wait longer, e.g. while you click around
set -uo pipefail
cd "$(dirname "$0")"
WAIT="${1:-15}"
REPORTS="$HOME/Library/Logs/DiagnosticReports"

echo "Running tests..."
swift test 2>&1 | tail -1
[ "${PIPESTATUS[0]}" -eq 0 ] || { echo "FAIL: tests failed. Run swift test for details."; exit 1; }

STAMP="$(mktemp)"
bash build.sh || { echo "FAIL: build failed."; rm -f "$STAMP"; exit 1; }

echo "Watching Phototron for $WAIT seconds..."
sleep "$WAIT"
fail=0
if ! pgrep -x Phototron > /dev/null; then
    echo "FAIL: Phototron is not running (it quit or crashed)."
    fail=1
fi
crash="$(find "$REPORTS" -name 'Phototron*' -newer "$STAMP" 2>/dev/null | head -1)"
if [ -n "$crash" ]; then
    echo "FAIL: new crash report: $crash"
    fail=1
fi
rm -f "$STAMP"
[ "$fail" -eq 0 ] && echo "PASS: tests pass, and the app launched and is still running."
exit "$fail"
