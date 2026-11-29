#!/usr/bin/env bash
# Build the app, run the headless Diagnostics in the iPhone 17 Simulator, print one "ROW id status" per row.
# Usage: scripts/diag-sim.sh <fqdn|scripted>   (the host is only ever an argument; nothing here stores it)
set -euo pipefail

[ $# -eq 1 ] || { echo "usage: $0 <fqdn|scripted>" >&2; exit 1; }
ARG=$1
cd "$(dirname "$0")/.."
mkdir -p build/diag

# bounded SECONDS CMD...: run CMD, stop only that child if it outlives the limit (exit 124).
# Wave 1 saw `simctl launch` hang forever on a wedged Simulator; this never touches the Simulator itself.
bounded() {
  local limit=$1 t=0 pid
  shift
  "$@" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$t" -ge "$limit" ]; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      echo "timed out after ${limit}s: $*" >&2
      return 124
    fi
    sleep 1
    t=$((t + 1))
  done
  wait "$pid"
}

xcodebuild build -project Portty.xcodeproj -scheme Portty -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' \
  -derivedDataPath build/dd -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO \
  > build/diag/build.log 2>&1 || { echo "build failed, see build/diag/build.log" >&2; exit 1; }

# Highest iOS runtime that has an "iPhone 17" (exact name, not Pro/Air).
UDID=$(xcrun simctl list devices available \
  | awk '/^-- iOS /{v=$3; next} /^-- /{v=""; next} v != "" && /^ +iPhone 17 \(/{print v, $0}' \
  | sort -V | tail -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
[ -n "$UDID" ] || { echo "no iPhone 17 simulator found" >&2; exit 1; }

bounded 300 xcrun simctl bootstatus "$UDID" -b > /dev/null
bounded 120 xcrun simctl install "$UDID" build/dd/Build/Products/Debug-iphonesimulator/Portty.app

# The exit status is judged from the PORTTY-DIAG line, not from simctl.
# 240 s: longer than the app's own 180 s watchdog, so a healthy run is never cut short.
bounded 240 xcrun simctl launch --console-pty --terminate-running-process "$UDID" app.portty.mobile \
  -diagnostics-autorun "$ARG" > "build/diag/$ARG.log" 2>&1 || true

tr -d '\r' < "build/diag/$ARG.log" | grep -a '^PORTTY-DIAG {' | tail -1 | sed 's/^PORTTY-DIAG //' > "build/diag/$ARG.json" || true
[ -s "build/diag/$ARG.json" ] || { echo "no PORTTY-DIAG line in build/diag/$ARG.log" >&2; exit 1; }

COUNT=$(plutil -extract rows raw -o - "build/diag/$ARG.json")
BAD=0
for ((i = 0; i < COUNT; i++)); do
  id=$(plutil -extract "rows.$i.id" raw -o - "build/diag/$ARG.json")
  status=$(plutil -extract "rows.$i.status" raw -o - "build/diag/$ARG.json")
  echo "ROW $id $status"
  if [ "$status" = fail ] || [ "$status" = interrupted ]; then BAD=1; fi
done

if grep -q 'cap=' "build/diag/$ARG.json"; then echo "results JSON contains a capability query" >&2; exit 1; fi
[ "$BAD" -eq 0 ] || { echo "a row failed or was interrupted" >&2; exit 1; }
echo "DIAG OK"
