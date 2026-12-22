#!/bin/zsh
# Baut die Debug-App nach build/DerivedData und zeigt nur Fehler und Warnungen.
set -euo pipefail
cd "${0:A:h}/.."
log=build/debug-build.log
mkdir -p build
if xcodebuild -project MemoryScan.xcodeproj -scheme MemoryScan -configuration Debug -derivedDataPath build/DerivedData build > "$log" 2>&1; then result=0; else result=1; fi
grep -E "^/.*(error|warning):|ld: |BUILD (SUCCEEDED|FAILED)" "$log" | sed "s|$PWD/||" | sort -u | head -60 || true
exit $result
