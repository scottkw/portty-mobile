#!/usr/bin/env bash
# duo-probe: build the app, launch the DIAGNOSTICS iPhone Duo probe (-duo-probe) on a Simulator, capture its
# DUO-PROBE lines into build/duo/probe-<slug>.log and one screenshot per display into build/duo/.
# Usage: scripts/duo-probe.sh [device-name] [seconds] [--keep] [--keyboard]
#   device-name  exact Simulator name (default "iPhone Duo"); the highest iOS runtime with that name is used
#   seconds      how long to capture before the screenshots (default 20)
#   --keep       leave the app running (its output keeps going to the log) for manual Device Hub steps
#   --keyboard   focus the "Probe keyboard" field 2 s after launch (keyboard rows without a tap)
# Exits 0 only if the log holds at least one DUO-PROBE|...window= line. Geometry only: the probe prints no host.
set -euo pipefail

usage() { echo "usage: $0 [device-name] [seconds] [--keep] [--keyboard]" >&2; exit 2; }

KEEP=0
EXTRA=()
POS=()
for a in "$@"; do
  case "$a" in
    --keep) KEEP=1 ;;
    --keyboard) EXTRA+=(-duo-probe-keyboard) ;;
    -*) usage ;;
    *) POS+=("$a") ;;
  esac
done
[ ${#POS[@]} -le 2 ] || usage
DEVICE=${POS[0]:-iPhone Duo}
SECS=${POS[1]:-20}
[[ "$SECS" =~ ^[0-9]+$ ]] || usage

cd "$(dirname "$0")/.."
ROOT=$(pwd)
OUT="$ROOT/build/duo"
mkdir -p "$OUT"
SLUG=$(printf '%s' "$DEVICE" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed 's/-$//')
LOG="$OUT/probe-$SLUG.log"

# bounded SECONDS CMD...: run CMD, stop only that child if it outlives the limit (exit 124). Same as diag-sim.sh.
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

# Highest iOS runtime that has a device with exactly this name.
UDID=$(xcrun simctl list devices available \
  | awk -v name="$DEVICE" '/^-- iOS /{v=$3; next} /^-- /{v=""; next}
      v != "" { line = $0; sub(/^ +/, "", line); if (index(line, name " (") == 1) print v, $0 }' \
  | sort -V | tail -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
[ -n "$UDID" ] || { echo "no Simulator named \"$DEVICE\"" >&2; exit 1; }

xcodebuild build -project Portty.xcodeproj -scheme Portty -configuration Debug \
  -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath build/dd -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO \
  > "$OUT/build-$SLUG.log" 2>&1 || { echo "build failed, see $OUT/build-$SLUG.log" >&2; exit 1; }

bounded 300 xcrun simctl bootstatus "$UDID" -b > /dev/null
bounded 120 xcrun simctl install "$UDID" build/dd/Build/Products/Debug-iphonesimulator/Portty.app

: > "$LOG"
# simctl launch returns once the app is up; --stdout keeps the app's standard output going to the log.
bounded 60 xcrun simctl launch --terminate-running-process --stdout="$LOG" "$UDID" app.portty.mobile -duo-probe ${EXTRA[@]+"${EXTRA[@]}"} > /dev/null
sleep "$SECS"

# A foldable needs --display: primary = outer, primary-1 = inner (Pitfall 6: may be black for minutes after boot).
if xcrun simctl io "$UDID" enumerate 2>/dev/null | grep -q 'primary-1'; then
  bounded 30 xcrun simctl io "$UDID" screenshot --display=primary "$OUT/$SLUG-outer.png" > /dev/null 2>&1 || true
  bounded 30 xcrun simctl io "$UDID" screenshot --display=primary-1 "$OUT/$SLUG-inner.png" > /dev/null 2>&1 || true
else
  bounded 30 xcrun simctl io "$UDID" screenshot "$OUT/$SLUG.png" > /dev/null 2>&1 || true
fi

[ "$KEEP" -eq 1 ] || xcrun simctl terminate "$UDID" app.portty.mobile > /dev/null 2>&1 || true

grep -q '^DUO-PROBE|.*window=' "$LOG" || { echo "no DUO-PROBE window line in $LOG" >&2; exit 1; }
echo "duo-probe OK: $(grep -c '^DUO-PROBE|' "$LOG") lines in $LOG (udid $UDID)"
