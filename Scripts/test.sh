#!/bin/bash
# Führt alle Tests aus und zeigt nur Fehler und die Zusammenfassung.
# Tests mit echten Modellen laufen nur, wenn `memoryscan-cli install` ausgeführt wurde.
set -uo pipefail
cd "$(dirname "$0")/../Packages/MemoryScanKit"
LOG="$(mktemp -t memoryscan-tests)"
if ! swift build --build-tests >"$LOG" 2>&1; then
  grep -E "error:" "$LOG" | sort -u | head -30
  exit 1
fi
swift test --skip-build "$@" >"$LOG" 2>&1
STATUS=$?
grep -E "recorded an issue|failed after|with [0-9]+ issue|skipped|Fatal error|Test run with" "$LOG" | sort -u
exit $STATUS
