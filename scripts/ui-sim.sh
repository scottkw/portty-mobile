#!/usr/bin/env bash
# Plan 02-13 device checklist in the Simulator: runs PorttyUITests on an iPhone 17 and an iPad and answers the tests'
# Mac-side requests (grid, claim, share, unshare, file checks) while they run.
#
# Usage: scripts/ui-sim.sh [iphone|ipad|se|both|duo] [-only-testing:PorttyUITests/DeviceChecklistUITests/testNN_...]
#        duo runs on the "iPhone Duo" Simulator (results labelled Duo; it boots in the Closed pose).
# Env:   UI_NO_MAC=1 for the fake-Mac layout tests (-only-testing:PorttyUITests/AccessibilityLayoutUITests),
#        UI_BG_SECS (default 120), UI_LOCK_SECS (default 600), UI_KILL=1 to run row 28 (kills and recreates
#        portty-mobile-spike as each device's last step).
#        UI_SIGN=adhoc signs the build ad hoc (as ci.yml does) instead of leaving it unsigned, so the app keeps its
#        keychain-access-groups entitlement and rows that save guest links can use the Simulator Keychain.
#        UI_GUEST_LINKS=off builds with the guest-link flag off (GUEST_LINKS_CONDITION= GUEST_LINKS_EXCLUDE=PorttyShare.appex,
#        as a review build) and tells the tests (PORTTY_UI_GUEST_LINKS=off, read by GuestFlagOffUITests). Default: on.
#        UI_RUNTIME=<version> (for example 26.5) picks only Simulators of that iOS runtime (the iOS 26 gating run);
#        unset picks the highest runtime holding the device name.
#        UI_RESET_GRID=1 claims portty-mobile-spike back to 220x50 at the end (after checklist rows that resize it);
#        off by default so a run that never touched that session leaves it alone.
#        UI_POSE_SECS (default 0) is how long a Duo row waits for a pose it asked for. A test's `pose <name>` request
#        (closed, closed-turned, open, open-turned, book, laptop) only appends "POSE-REQUEST <name> <time>" to
#        build/ui/pose-requests.txt and prints it to stderr for whoever sets the pose in Device Hub; it touches no Mac.
#        With 0, rows that need a pose skip.
#
# Names: the Mac, peer and offline-device names come from `tailscale status --json` at runtime and reach the tests
# only as environment variables. Every log line passes through redact() before it is written; the result bundle
# lives in a temp folder that is deleted on exit. Results: build/ui/results.txt, screenshots: build/ui/shots/.
set -euo pipefail
cd "$(dirname "$0")/.."

WHICH=${1:-both}
shift || true

# launchms: the test's relaunch time (epoch seconds) as `log show --start` takes it; fails unless all digits.
log_start() { [[ ${1:-} =~ ^[0-9]{9,11}$ ]] && date -r "$1" '+%Y-%m-%d %H:%M:%S'; }

if [ "$WHICH" = selfcheck ]; then # scripts/ui-sim.sh selfcheck: the launchms guard, no build or Simulator
  now=$(date +%s)
  [ "$(date -j -f '%Y-%m-%d %H:%M:%S' "$(log_start "$now")" +%s)" = "$now" ] || { echo "selfcheck: round trip" >&2; exit 1; }
  for bad in '' 12 'x1796000000' '1796000000;id' '$(id)'; do
    ! log_start "$bad" > /dev/null || { echo "selfcheck: accepted '$bad'" >&2; exit 1; }
  done
  echo "selfcheck ok"
  exit 0
fi
SESSION=portty-mobile-spike
OUT=$PWD/build/ui
RPC=$OUT/rpc
SHOTS=$OUT/shots
# Result bundles hold typed names, so they live under build/ (gitignored) and are deleted after each device run.
BUNDLES=$OUT/bundles
trap 'rm -rf "$BUNDLES"' EXIT
mkdir -p "$OUT" "$SHOTS"
exec 3>&2  # answer() runs with stderr folded into the response; fd 3 keeps the script's own stderr
rm -rf "$RPC" && mkdir -p "$RPC"

if [ "${UI_NO_MAC:-0}" = 1 ]; then
  # Fake-Mac tests only (AccessibilityLayoutUITests, -uitest-scripted): no tailnet lookup, no Mac request.
  MAC=no-mac.invalid PEER=peer.invalid OFFLINE=offline.invalid  # the short name no-mac is redacted too
else
  STATUS=$(tailscale status --json)
  MAC=$(jq -r '.Self.DNSName | rtrimstr(".")' <<<"$STATUS")
  # An online untagged Linux peer on this account (runs no Portty), and any offline peer.
  PEER=$(jq -r '[.Peer[] | select(.Online and .OS == "linux" and (.Tags // [] | length) == 0)][0].DNSName // "" | rtrimstr(".")' <<<"$STATUS")
  OFFLINE=$(jq -r '[.Peer[] | select(.Online | not)][0].DNSName // "" | rtrimstr(".")' <<<"$STATUS")
  [ -n "$MAC" ] && [ -n "$PEER" ] && [ -n "$OFFLINE" ] || { echo "need this Mac, an online Linux peer and an offline peer on the tailnet" >&2; exit 1; }
fi

redact() {
  sed -l -E -e "s/$MAC/<this-mac>/g" -e "s/${MAC%%.*}/<this-mac>/g" -e "s/$PEER/<peer>/g" -e "s/$OFFLINE/<offline>/g" \
    -e 's/[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.ts\.net/<magicdns>/g' -e 's/100\.[0-9]+\.[0-9]+\.[0-9]+/<tailnet-ip>/g'
}

# The grid helper as plans 02-06 and 02-13 run it. Not compiled: a new unsigned binary gets no answer from the Mac
# (status 0, likely macOS Local Network privacy), while the interpreter run works.
capfix() { swift scripts/capture-fixtures.swift "$@"; }

udid_for() { # highest iOS runtime (or exactly UI_RUNTIME) holding a device with this exact name
  xcrun simctl list devices available |
    awk -v name="$1" -v want="${UI_RUNTIME:-}" '/^-- iOS /{v=$3; if (want != "" && v != want) v=""; next} /^-- /{v=""; next}
      v != "" && index($0, "    " name " (") == 1 {print v, $0}' |
    sort -V | tail -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/'
}

# One Mac-side request. Only these commands exist; kill only when UI_KILL=1.
answer() {
  local udid=$1
  shift
  case "$1 ${2:-} ${3:-}" in
    "grid  ") capfix grid "$MAC" "$SESSION" 2>&1 ;;
    claim\ *)
      [[ ${2:-} =~ ^[0-9]{1,4}$ && ${3:-} =~ ^[0-9]{1,4}$ ]] || { echo "bad claim"; return; }
      capfix claim "$MAC" "$SESSION" "$2" "$3" 2>&1 ;;
    "share  " | "unshare  ") portty "$1" "$SESSION" > /dev/null 2>&1 && echo ok || echo "failed" ;;
    "kill  ")
      if [ "${UI_KILL:-0}" = 1 ]; then portty kill "$SESSION" > /dev/null 2>&1 && echo ok || echo failed; else echo "kill not allowed"; fi ;;
    "wc  ") wc -c < /tmp/p.txt 2>/dev/null | tr -d ' ' || echo -1 ;;
    "keys  ") xxd -p /tmp/pmkeys.bin 2>/dev/null | tr -d '\n' ;;
    "vim  ") cat /tmp/pmvim.txt 2>/dev/null ;;
    "ctr  ") cat /tmp/pmctr 2>/dev/null ;;
    launchms\ *) # the app's launch-to-live time of a desktop launch logged since the test's relaunch at epoch $2
      local since
      since=$(log_start "${2:-}") || { echo "bad launchms"; return; }
      xcrun simctl spawn "$udid" log show --start "$since" --style compact \
        --predicate 'subsystem == "app.portty.mobile" AND category == "launch"' 2>/dev/null |
        grep -o 'launch to live [0-9]* ms desktop' | tail -1 | awk '{print $4}' ;;
    "appearance light " | "appearance dark ") xcrun simctl ui "$udid" appearance "$2" && echo ok ;;
    # Plan 04-13 layout backstop: only these two sizes; "default" is the system's Large.
    "contentsize default ") xcrun simctl ui "$udid" content_size large && echo ok ;;
    "contentsize accessibility-extra-extra-extra-large ") xcrun simctl ui "$udid" content_size "$2" && echo ok ;;
    "pbcopy  ") # about 100 KB of 78-byte lines (a canonical tty caps a line at 1024 bytes); prints the byte count
      local i text=$OUT/paste.txt x
      x=$(printf 'x%.0s' $(seq 1 66))
      for ((i = 1; i <= 1300; i++)); do printf 'line %05d %s\n' "$i" "$x"; done > "$text"
      xcrun simctl pbcopy "$udid" < "$text" && wc -c < "$text" | tr -d ' ' ;;
    "pbpaste  ") xcrun simctl pbpaste "$udid" | wc -c | tr -d ' ' ;;
    "src  ") # the same ~100 KB text as a file the session can cat
      local i x
      x=$(printf 'x%.0s' $(seq 1 66))
      for ((i = 1; i <= 1300; i++)); do printf 'line %05d %s\n' "$i" "$x"; done > /tmp/pmsrc.txt
      wc -c < /tmp/pmsrc.txt | tr -d ' ' ;;
    pose\ *) # Duo rows: record which pose the Device Hub operator should set (no command is built from it)
      case "${2:-}" in
        closed | closed-turned | open | open-turned | book | laptop)
          [ -z "${3:-}" ] || { echo "bad pose"; return; }
          echo "POSE-REQUEST $2 $(date '+%H:%M:%S')" | tee -a "$OUT/pose-requests.txt" >&3  # the script's stderr
          echo ok ;;
        *) echo "bad pose" ;;
      esac ;;
    *) echo "unknown request" ;;
  esac
}

serve() { # answer requests until the test process ($1) exits
  local pid=$1 udid=$2 req id cmd
  while kill -0 "$pid" 2>/dev/null; do
    for req in "$RPC"/req.*; do
      [ -e "$req" ] || continue
      id=${req##*/req.}
      cmd=$(cat "$req")
      rm -f "$req"
      answer "$udid" $cmd 2>&1 | redact > "$RPC/tmp-res.$id" || true  # a failed check is an answer, not a crash
      mv "$RPC/tmp-res.$id" "$RPC/res.$id"
      echo "MAC-REQUEST ${cmd%% *} -> $(head -c 120 "$RPC/res.$id")" | redact >> "$OUT/rpc.log"
    done
    sleep 0.3
  done
}

# Captured listing, not a live pipe: grep -q can SIGPIPE portty and pipefail would flip the answer (and recreate a duplicate).
spike_listed() { grep -q "\"name\": *\"$SESSION\"" <<<"$(portty list --local --json)"; }
recreate_spike() { # same mechanism as plan 02-03: new in /tmp, rename, share; then the checklist grid
  local id
  id=$(portty new /tmp | tail -1 | tr -d '[:space:]')
  [ -n "$id" ] || { echo "RECREATE FAILED: portty new returned no id" >&2; return 1; }
  portty rename "$id" "$SESSION" > /dev/null
  portty share "$SESSION" > /dev/null
  spike_listed || { echo "RECREATE FAILED: $SESSION not listed" >&2; return 1; }
  echo "recreated and shared $SESSION"
  sleep 2
  capfix claim "$MAC" "$SESSION" 220 50 | redact
}

if [ "${UI_SIGN:-}" = adhoc ]; then SIGNING=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=-); else SIGNING=(CODE_SIGNING_ALLOWED=NO); fi
GUEST=()
if [ "${UI_GUEST_LINKS:-on}" = off ]; then GUEST=(GUEST_LINKS_CONDITION= GUEST_LINKS_EXCLUDE=PorttyShare.appex); fi
xcodebuild build-for-testing -project Portty.xcodeproj -scheme PorttyUITests \
  -destination "platform=iOS Simulator,id=$(udid_for "iPhone 17")" -derivedDataPath build/dd \
  -skipPackagePluginValidation "${SIGNING[@]}" ${GUEST[@]+"${GUEST[@]}"} 2>&1 | redact > "$OUT/build.log" ||
  { echo "build failed, see build/ui/build.log" >&2; exit 1; }

run_device() {
  local label=$1 name=$2 udid log
  shift 2
  udid=$(udid_for "$name")
  [ -n "$udid" ] || { echo "no $name simulator" >&2; return 1; }
  log=$OUT/$label.log
  echo "== $label: $name"
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b > /dev/null
  xcrun simctl ui "$udid" appearance light
  # Test-runner environment: xcodebuild strips the TEST_RUNNER_ prefix.
  TEST_RUNNER_PORTTY_UI_MAC=$MAC TEST_RUNNER_PORTTY_UI_PEER=$PEER TEST_RUNNER_PORTTY_UI_OFFLINE=$OFFLINE \
  TEST_RUNNER_PORTTY_UI_RPC=$RPC TEST_RUNNER_PORTTY_UI_SHOTS=$SHOTS TEST_RUNNER_PORTTY_UI_KILL=${UI_KILL:-0} \
  TEST_RUNNER_PORTTY_UI_BG_SECS=${UI_BG_SECS:-120} TEST_RUNNER_PORTTY_UI_LOCK_SECS=${UI_LOCK_SECS:-600} \
  TEST_RUNNER_PORTTY_UI_GUEST_LINKS=${UI_GUEST_LINKS:-on} \
  TEST_RUNNER_PORTTY_UI_LABEL=$label TEST_RUNNER_PORTTY_UI_POSE_SECS=${UI_POSE_SECS:-0} \
    caffeinate -i xcodebuild test-without-building -project Portty.xcodeproj -scheme PorttyUITests \
      -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build/dd \
      -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
      -maximum-test-execution-time-allowance 1200 \
      -resultBundlePath "$BUNDLES/$label.xcresult" "$@" 2>&1 | redact > "$log" &
  local pid=$!
  # Watchdog: a run that outlives UI_RUN_LIMIT (default 75 min) is stopped, so a wedged Simulator or a sleeping
  # laptop cannot block the next device. caffeinate -i only stops idle sleep; a closed lid still sleeps.
  ( sleep "${UI_RUN_LIMIT:-4500}"; pkill -f "xcodebuild test-without-building.*id=$udid" && echo "WATCHDOG: stopped the $label run" >&2 ) &
  local watchdog=$!
  serve "$pid" "$udid"
  wait "$pid" || true
  kill "$watchdog" 2>/dev/null || true
  rm -rf "$BUNDLES"
  grep -a '^PORTTY-UI|' "$log" | tee -a "$OUT/results.txt" || true
  grep -aE "error: |Test Case .*(passed|failed)|\\*\\* TEST" "$log" | sed -E 's/^.*(Test Case|error:)/\1/' | tail -40
  xcrun simctl ui "$udid" appearance light
  xcrun simctl ui "$udid" content_size large  # contentsize default, whatever the run left behind
  if [ "${UI_KILL:-0}" = 1 ]; then
    if ! spike_listed; then
      recreate_spike
    fi
  fi
}

: > "$OUT/results.txt"
: > "$OUT/rpc.log"
case "$WHICH" in
  iphone) run_device iphone "iPhone 17" "$@" ;;
  ipad) run_device ipad "iPad Pro 11-inch (M5)" "$@" ;;
  se) run_device se "iPhone SE (3rd generation)" "$@" ;;  # 320 pt wide; create it with xcrun simctl create
  both) run_device iphone "iPhone 17" "$@"; run_device ipad "iPad Pro 11-inch (M5)" "$@" ;;
  duo) run_device duo "iPhone Duo" "$@" ;;
  *) echo "usage: $0 [iphone|ipad|se|both|duo] [xcodebuild args]" >&2; exit 1 ;;
esac

# The checklist grid at the end, whatever happened above, only when asked (UI_RESET_GRID=1).
if [ "${UI_RESET_GRID:-0}" = 1 ] && [ "${UI_NO_MAC:-0}" != 1 ] && spike_listed; then
  capfix claim "$MAC" "$SESSION" 220 50 | redact
fi
rm -f /tmp/p.txt /tmp/pmkeys.bin /tmp/pmvim.txt /tmp/pmctr /tmp/pmsrc.txt
