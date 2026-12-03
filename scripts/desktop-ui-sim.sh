#!/usr/bin/env bash
# Plan 03-06 desktop checklist in the Simulator: runs PorttyUITests/DesktopChecklistUITests on an iPhone 17 and an
# iPad against this Mac's desktop, and answers the tests' Mac-side clipboard requests while they run.
#
# Usage: scripts/desktop-ui-sim.sh [iphone|ipad|both|narrow] [xcodebuild args]
#   narrow: the available iPhone Simulator with the smallest logical width runs only row D16 (key row overflow).
#   iphone and both end with scripts/sec02-sim-review.sh on the iPhone Simulator (logs and a crash report).
# Needs: this Mac on the tailnet with Portty running and Always-available desktop on (this script never changes it).
#
# SAFETY: the test Mac is the developer's own Mac. The tests never tap, drag, swipe, pinch or type on the desktop
# stage (except D8's one tap in View Only, which the page drops), and this script sends no input to the Mac. Its only
# Mac-side actions are the clipboard requests below. The first clip-save keeps the Mac's clipboard (text) for the whole
# run, and the exit trap puts it back whatever happened.
#
# Names: the Mac name comes from `tailscale status --json` (Self only) and reaches the tests only as an environment
# variable. Every log line passes through redact(). The result bundle and the saved clipboard live in a temp folder
# that is deleted on exit. Results: build/ui/desktop-results.txt, screenshots: build/ui/shots/desk-*.png (they hold
# the Mac's name and screen: review them, delete them, never commit them).
set -euo pipefail
cd "$(dirname "$0")/.."

WHICH=${1:-both}
shift || true
OUT=$PWD/build/ui
SHOTS=$OUT/shots
RESULTS=$OUT/desktop-results.txt
TMP=$(mktemp -d)
# Requests and answers (clip-get answers are clipboard text) live in the temp folder, never under build/ui (WR-08).
RPC=$TMP/rpc
# shellcheck disable=SC2329 # called by the EXIT trap
restore_clip() { [ -f "$TMP/clip-saved" ] && pbcopy < "$TMP/clip-saved" && echo "Mac clipboard restored"; rm -rf "$TMP"; }
trap restore_clip EXIT
trap 'exit 130' INT TERM
mkdir -p "$OUT" "$SHOTS"
rm -rf "$OUT/desktop-rpc" && mkdir -p "$RPC"  # an older run kept its answers there

# -e and // empty: a missing or null name is empty, never the word "null" (IN-05).
MAC=$(tailscale status --json | jq -er '.Self.DNSName // empty | rtrimstr(".")') || MAC=""
[ -n "$MAC" ] || { echo "this Mac is not on the tailnet" >&2; exit 1; }

redact() {
  sed -l -E -e "s/$MAC/<this-mac>/g" -e "s/${MAC%%.*}/<this-mac>/g" \
    -e 's/[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.ts\.net/<magicdns>/g' -e 's/100\.[0-9]+\.[0-9]+\.[0-9]+/<tailnet-ip>/g'
}

narrow_udid() { # the available iPhone with the smallest logical width (main screen pixels / scale), newest runtime first
  xcrun simctl list devicetypes --json > "$TMP/types.json"
  xcrun simctl list devices available --json > "$TMP/devices.json"
  python3 -I - "$TMP/types.json" "$TMP/devices.json" <<'PY'
import json, plistlib, re, sys
types = {t["identifier"]: t for t in json.load(open(sys.argv[1]))["devicetypes"]}
best = []
for runtime, devices in json.load(open(sys.argv[2]))["devices"].items():
    m = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
    if not m:
        continue
    for d in devices:
        t = types.get(d["deviceTypeIdentifier"])
        if not t or t.get("productFamily") != "iPhone":
            continue
        with open(t["bundlePath"] + "/Contents/Resources/capabilities.plist", "rb") as f:
            screen = plistlib.load(f)["capabilities"]["ScreenDimensionsCapability"]
        best.append((screen["main-screen-width"] / screen["main-screen-scale"], -int(m[1]), -int(m[2]), d["udid"]))
print(min(best)[3] if best else "")
PY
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
    clip-save) { [ -f "$TMP/clip-saved" ] || pbpaste > "$TMP/clip-saved"; } && echo ok ;;  # the first save is the original
    clip-set)
      [[ $arg =~ ^[A-Za-z0-9-]{1,40}$ && -z ${3:-} ]] || { echo "bad word"; return; }
      printf '%s' "$arg" | pbcopy && echo ok ;;
    clip-get) pbpaste ;;
    clip-restore) [ -f "$TMP/clip-saved" ] && pbcopy < "$TMP/clip-saved" && echo ok || echo "nothing saved" ;;
    *) echo "unknown request" ;;
  esac
}

serve() { # answer requests until the test process ($1) exits
  local pid=$1 req id words summary
  while kill -0 "$pid" 2>/dev/null; do
    for req in "$RPC"/req.*; do
      [ -e "$req" ] || continue
      id=${req##*/req.}
      read -r -a words < "$req" || true
      rm -f "$req"
      answer "${words[@]:-}" 2>&1 | redact > "$RPC/tmp-res.$id" || true  # a failed check is an answer, not a crash
      mv "$RPC/tmp-res.$id" "$RPC/res.$id"
      # clip-get's answer is clipboard text: log its size only.
      if [ "${words[0]:-}" = clip-get ]; then summary="$(wc -c < "$RPC/res.$id" | tr -d ' ') bytes"; else summary=$(head -c 120 "$RPC/res.$id"); fi
      echo "MAC-REQUEST ${words[0]:-} -> $summary" | redact >> "$OUT/desktop-rpc.log"
    done
    sleep 0.3
  done
}

xcodebuild build-for-testing -project Portty.xcodeproj -scheme PorttyUITests \
  -destination "platform=iOS Simulator,id=$(udid_for "iPhone 17")" -derivedDataPath build/dd \
  -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO 2>&1 | redact > "$OUT/desktop-build.log" ||
  { echo "build failed, see build/ui/desktop-build.log" >&2; exit 1; }

FAILED=0
ONLY=${UI_ONLY:-PorttyUITests/DesktopChecklistUITests}  # UI_ONLY narrows a rerun to one row
NARROW=0
run_device() { # label udid [xcodebuild args]
  local label=$1 udid=$2 log
  shift 2
  [ -n "$udid" ] || { echo "no $label simulator" >&2; FAILED=1; return; }
  log=$OUT/desktop-$label.log
  echo "== $label: $(xcrun simctl list devices | grep -F "$udid" | sed -E 's/ \(.*//; s/^ +//')"
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b > /dev/null
  xcrun simctl ui "$udid" appearance light
  # Test-runner environment: xcodebuild strips the TEST_RUNNER_ prefix.
  TEST_RUNNER_PORTTY_UI_MAC=$MAC TEST_RUNNER_PORTTY_UI_RPC=$RPC TEST_RUNNER_PORTTY_UI_SHOTS=$SHOTS \
  TEST_RUNNER_PORTTY_UI_NARROW=$NARROW \
    caffeinate -i xcodebuild test-without-building -project Portty.xcodeproj -scheme PorttyUITests \
      -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build/dd -parallel-testing-enabled NO \
      -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
      "-only-testing:$ONLY" \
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

# narrow adds its D16 line to the last both run's results instead of starting over.
[ "$WHICH" = narrow ] || : > "$RESULTS"
: > "$OUT/desktop-rpc.log"
case "$WHICH" in
  iphone) run_device iphone "$(udid_for "iPhone 17")" "$@" ;;
  ipad) run_device ipad "$(udid_for "iPad Pro 11-inch (M5)")" "$@" ;;
  both) run_device iphone "$(udid_for "iPhone 17")" "$@"; run_device ipad "$(udid_for "iPad Pro 11-inch (M5)")" "$@" ;;
  narrow)
    # D16 opens the desktop itself (reset, add this Mac), so it runs alone.
    ONLY=PorttyUITests/DesktopChecklistUITests/testDx16_NarrowKeyRow NARROW=1
    run_device narrow "$(narrow_udid)" "$@" ;;
  *) echo "usage: $0 [iphone|ipad|both|narrow] [xcodebuild args]" >&2; exit 1 ;;
esac

# SEC-02: the app's unified log and a forced crash report on the iPhone Simulator, after the rows above.
if [ "$WHICH" = iphone ] || [ "$WHICH" = both ]; then
  scripts/sec02-sim-review.sh "$(udid_for "iPhone 17")" 2>&1 | redact | tee "$OUT/sec02-sim.log" || FAILED=1
  grep -qE '^SEC02-SIM logs=[1-9][0-9]* crash=yes hits=0$' "$OUT/sec02-sim.log" || FAILED=1
fi

grep -q '|fail|' "$RESULTS" && FAILED=1
[ -s "$RESULTS" ] || FAILED=1
exit "$FAILED"
