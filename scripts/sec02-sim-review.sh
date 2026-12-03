#!/usr/bin/env bash
# SEC-02 review of one Simulator after real terminal and desktop use (plan 03-17, ROADMAP Phase 3 criterion 4).
#   1. The app's unified log (subsystem app.portty.mobile, last 2 h): needs at least one entry, so the scan is not
#      vacuous, and fails on any line holding a secret pattern.
#   2. A forced crash report: launches the app, lets it reach the host list, sends SIGABRT, waits up to 30 s for a new
#      Portty crash report in ~/Library/Logs/DiagnosticReports and fails if none appears or if it holds a pattern. The
#      report is deleted on exit.
# Patterns: cap=, tskey-, "Bearer ", Authorization, a run of 100 or more base64url characters, and the planted values of
# the hosted SEC-02 tests (SEC02SESSIONCAP, SEC02DESKTOPCAP, Sec02Pw!, fake-pw-0451-not-real).
# Prints one summary line, `SEC02-SIM logs=<n> crash=<yes|no> hits=<n>`, and no names; a hit prints only its source and
# pattern, never the line. Exits 1 on any hit, on zero log entries or on no crash report.
# Usage: scripts/sec02-sim-review.sh <simulator-udid>
set -euo pipefail

UDID=${1:?usage: $0 <simulator-udid>}
BUNDLE=app.portty.mobile
REPORTS=$HOME/Library/Logs/DiagnosticReports
PATTERNS=('cap=' 'tskey-' 'Bearer ' 'Authorization' '[A-Za-z0-9_-]{100,}' 'SEC02SESSIONCAP' 'SEC02DESKTOPCAP' 'Sec02Pw!'
  'fake-pw-0451-not-real')
TMP=$(mktemp -d)
NEW_REPORT=""
# shellcheck disable=SC2329 # called by the EXIT trap
cleanup() { [ -n "$NEW_REPORT" ] && rm -f "$NEW_REPORT"; rm -rf "$TMP"; }
trap cleanup EXIT
trap 'exit 130' INT TERM

# -e and // empty: a missing or null name is empty, never the word "null" (IN-05).
MAC=$(tailscale status --json | jq -er '.Self.DNSName // empty | rtrimstr(".")') || MAC=""
[ -n "$MAC" ] || { echo "Tailscale has no DNS name for this Mac" >&2; exit 1; }
redact() { # same rules as desktop-ui-sim.sh
  sed -l -E -e "s/$MAC/<this-mac>/g" -e "s/${MAC%%.*}/<this-mac>/g" \
    -e 's/[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.ts\.net/<magicdns>/g' -e 's/100\.[0-9]+\.[0-9]+\.[0-9]+/<tailnet-ip>/g'
}

HITS=0
scan() { # scan <label> <file>: counts matching lines per pattern, prints no content
  local label=$1 file=$2 pattern n
  for pattern in "${PATTERNS[@]}"; do
    n=$(grep -cE -- "$pattern" "$file" || true)
    if [ "$n" -gt 0 ]; then
      echo "SEC02-SIM HIT: $label matches /$pattern/ on $n line(s)"
      HITS=$((HITS + n))
    fi
  done
}

# Everything printed below passes through redact().
exec > >(redact) 2>&1

xcrun simctl bootstatus "$UDID" -b > /dev/null

# 1. Unified log.
xcrun simctl spawn "$UDID" log show --style compact --last 2h --predicate "subsystem == \"$BUNDLE\"" > "$TMP/log.txt"
LOGS=$(grep -cE '^[0-9]{4}-[0-9]{2}-[0-9]{2} ' "$TMP/log.txt" || true)
scan "unified log" "$TMP/log.txt"

# 2. Forced crash report.
CRASH=no
[ -d "$REPORTS" ] || echo "SEC02-SIM: $REPORTS does not exist, so macOS writes no crash report (this script does not create it)"
touch "$TMP/mark"
APP=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" app)
xcrun simctl launch "$UDID" "$BUNDLE" > /dev/null
sleep 5  # the host list
PID=$(pgrep -nf "$APP/" || true)
if [ -n "$PID" ]; then
  kill -ABRT "$PID"
  for _ in $(seq 30); do
    NEW_REPORT=$(find "$REPORTS" -maxdepth 1 -type f -name 'Portty*' -newer "$TMP/mark" 2>/dev/null | head -1 || true)
    [ -n "$NEW_REPORT" ] && break
    sleep 1
  done
else
  echo "SEC02-SIM: the app's process was not found after launch"
fi
if [ -n "$NEW_REPORT" ]; then
  CRASH=yes
  sleep 1  # the writer may still be finishing the file
  scan "crash report" "$NEW_REPORT"
fi

echo "SEC02-SIM logs=$LOGS crash=$CRASH hits=$HITS"
[ "$LOGS" -gt 0 ] && [ "$CRASH" = yes ] && [ "$HITS" -eq 0 ]
