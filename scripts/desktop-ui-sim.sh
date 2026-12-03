#!/usr/bin/env bash
# Plan 03-06 desktop checklist in the Simulator: runs PorttyUITests/DesktopChecklistUITests on an iPhone 17 and an
# iPad against this Mac's desktop, and answers the tests' Mac-side clipboard requests while they run.
#
# Usage: scripts/desktop-ui-sim.sh [iphone|ipad|both] [xcodebuild args]
# Needs: this Mac on the tailnet with Portty running and Always-available desktop on (this script never changes it).
#
# SAFETY: the test Mac is the developer's own Mac. The tests never tap, drag, swipe, pinch or type on the desktop
# stage, and this script sends no input to the Mac. Its only Mac-side actions are the clipboard requests below.
#
# Names: the Mac name comes from `tailscale status --json` (Self only) and reaches the tests only as an environment
# variable. Every log line passes through redact(). The result bundle and the saved clipboard live in a temp folder
# that is deleted on exit. Results: build/ui/desktop-results.txt, screenshots (none yet): build/ui/shots/.
set -euo pipefail
cd "$(dirname "$0")/.."

WHICH=${1:-both}
shift || true
OUT=$PWD/build/ui
RPC=$OUT/desktop-rpc
SHOTS=$OUT/shots
RESULTS=$OUT/desktop-results.txt
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$OUT" "$SHOTS"
rm -rf "$RPC" && mkdir -p "$RPC"

MAC=$(tailscale status --json | jq -r '.Self.DNSName | rtrimstr(".")')
[ -n "$MAC" ] || { echo "this Mac is not on the tailnet" >&2; exit 1; }

redact() {
  sed -l -E -e "s/$MAC/<this-mac>/g" -e "s/${MAC%%.*}/<this-mac>/g" \
    -e 's/[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.ts\.net/<magicdns>/g' -e 's/100\.[0-9]+\.[0-9]+\.[0-9]+/<tailnet-ip>/g'
}

udid_for() { # highest iOS runtime holding a device with this exact name
  xcrun simctl list devices available |
    awk -v name="$1" '/^-- iOS /{v=$3; next} /^-- /{v=""; next} v != "" && index($0, "    " name " (") == 1 {print v, $0}' |
    sort -V | tail -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/'
}

# One Mac-side request. Fixed whitelist; request text is never evaluated by a shell.
answer() {
  local cmd=${1:-} arg=${2:-}
  case "$cmd" in
    clip-save) pbpaste > "$TMP/clip-saved" && echo ok ;;
    clip-set)
      [[ $arg =~ ^[A-Za-z0-9-]{1,40}$ && -z ${3:-} ]] || { echo "bad word"; return; }
      printf '%s' "$arg" | pbcopy && echo ok ;;
    clip-get) pbpaste ;;
    clip-restore) [ -f "$TMP/clip-saved" ] && pbcopy < "$TMP/clip-saved" && echo ok || echo "nothing saved" ;;
    *) echo "unknown request" ;;
  esac
}

serve() { # answer requests until the test process ($1) exits
  local pid=$1 req id words
  while kill -0 "$pid" 2>/dev/null; do
    for req in "$RPC"/req.*; do
      [ -e "$req" ] || continue
      id=${req##*/req.}
      read -r -a words < "$req" || true
      rm -f "$req"
      answer "${words[@]:-}" 2>&1 | redact > "$RPC/tmp-res.$id" || true  # a failed check is an answer, not a crash
      mv "$RPC/tmp-res.$id" "$RPC/res.$id"
      echo "MAC-REQUEST ${words[0]:-} -> $(head -c 120 "$RPC/res.$id")" | redact >> "$OUT/desktop-rpc.log"
    done
    sleep 0.3
  done
}

xcodebuild build-for-testing -project Portty.xcodeproj -scheme PorttyUITests \
  -destination "platform=iOS Simulator,id=$(udid_for "iPhone 17")" -derivedDataPath build/dd \
  -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO 2>&1 | redact > "$OUT/desktop-build.log" ||
  { echo "build failed, see build/ui/desktop-build.log" >&2; exit 1; }

FAILED=0
run_device() {
  local label=$1 name=$2 udid log
  shift 2
  udid=$(udid_for "$name")
  [ -n "$udid" ] || { echo "no $name simulator" >&2; FAILED=1; return; }
  log=$OUT/desktop-$label.log
  echo "== $label: $name"
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b > /dev/null
  xcrun simctl ui "$udid" appearance light
  # Test-runner environment: xcodebuild strips the TEST_RUNNER_ prefix.
  TEST_RUNNER_PORTTY_UI_MAC=$MAC TEST_RUNNER_PORTTY_UI_RPC=$RPC TEST_RUNNER_PORTTY_UI_SHOTS=$SHOTS \
    caffeinate -i xcodebuild test-without-building -project Portty.xcodeproj -scheme PorttyUITests \
      -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build/dd -parallel-testing-enabled NO \
      -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
      -only-testing:PorttyUITests/DesktopChecklistUITests \
      -resultBundlePath "$TMP/$label.xcresult" "$@" 2>&1 | redact > "$log" &
  local pid=$!
  # Watchdog: a wedged Simulator cannot block the next device (UI_RUN_LIMIT seconds, default 20 min).
  ( sleep "${UI_RUN_LIMIT:-1200}"; pkill -f "xcodebuild test-without-building.*id=$udid" && echo "WATCHDOG: stopped the $label run" >&2 ) &
  local watchdog=$!
  serve "$pid" || true
  wait "$pid" || true
  kill "$watchdog" 2>/dev/null || true
  rm -rf "$TMP/$label.xcresult"
  grep -a '^PORTTY-UI|' "$log" | tee -a "$RESULTS" || true
  grep -aE "error: |Test Case .*(passed|failed)|\\*\\* TEST" "$log" | sed -E 's/^.*(Test Case|error:)/\1/' | tail -20
  grep -aqE '\*\* TEST (EXECUTE )?SUCCEEDED \*\*' "$log" || FAILED=1
}

: > "$RESULTS"
: > "$OUT/desktop-rpc.log"
case "$WHICH" in
  iphone) run_device iphone "iPhone 17" "$@" ;;
  ipad) run_device ipad "iPad Pro 11-inch (M5)" "$@" ;;
  both) run_device iphone "iPhone 17" "$@"; run_device ipad "iPad Pro 11-inch (M5)" "$@" ;;
  *) echo "usage: $0 [iphone|ipad|both] [xcodebuild args]" >&2; exit 1 ;;
esac

grep -q '|fail|' "$RESULTS" && FAILED=1
[ -s "$RESULTS" ] || FAILED=1
exit "$FAILED"
