#!/usr/bin/env bash
# Plan 05-13 live guest rows in the Simulator: runs PorttyUITests/GuestLiveUITests on an iPhone 17 and an iPad
# against a Share Desktop this script starts on this Mac, and answers the tests' host-side requests (admit, deny,
# grant, revoke, stop, restart, safari-open) through Portty's own local share API while they run.
#
# Usage: scripts/guest-ui-sim.sh [iphone|ipad|both] [xcodebuild args]
#        scripts/guest-ui-sim.sh harness   (no build or Simulator: start a share and answer requests until
#                                           $RPC/done appears; the self-test runs it against a fake socket)
# Env:   PORTTY_SOCK  the share API socket (default: found from the running Portty process with lsof)
#        GUEST_UI_MAC this Mac's MagicDNS name (default: Self.DNSName from `tailscale status --json`)
#        UI_SLOW=1    also runs GL9 (waits 5 min 10 s for the Mac's admit timeout)
# Needs: this Mac on the tailnet, the Portty app (window) running, and no Share Desktop already running.
#
# SAFETY: the test Mac is the developer's own Mac.
# - The tests never tap, drag, swipe, pinch or type on the desktop stage or the web view; this script sends no
#   pointer or key input to the Mac. Grants are toggled only to observe the guest's chrome.
# - It only ever touches the share it started in this run. Before anything else it runs `share GET /desktop/share`;
#   if a share is already running (for example the user's own) it writes a PORTTY-UI na line and exits 2 without
#   any other call. It records the link of the share it starts as OWN_LINK and confirms the API still reports that
#   link (own_share_active) before every stop, restart, admit, deny, grant and revoke; otherwise it writes a
#   PORTTY-UI fail line and exits 2 without acting. The EXIT trap calls stop_own_share, which stops only that share
#   (it re-checks the link first) and warns on the console when it cannot confirm that share stopped.
# - It admits or denies only requests from this Mac's own node (the Simulator uses this Mac's tailnet identity) and
#   changes rights only for the viewer it recorded after its own admit (VIEWER_ID).
# - Its one action outside the share API: if the API is missing or answers that the Portty window is not running,
#   it may run `open -a Portty` once. That is an unattended launch of the user's own Portty app; it changes no
#   setting. No Mac-side change: only Portty's shipped local share API is called.
# - The link never reaches stdout or a log: it goes only into the RPC answer file (mode 600, build/ui/guest-rpc)
#   that the test reads, deletes and types. redact() removes MagicDNS names, tailnet addresses and cap values from
#   every log line. Results: build/ui/guest-live-results.txt. Screenshots (build/ui/shots/guest-live-*.png) show the
#   Mac's screen: review them, delete them, never commit them.
set -euo pipefail
cd "$(dirname "$0")/.."

WHICH=${1:-both}
shift || true
OUT=$PWD/build/ui
SHOTS=$OUT/shots
RESULTS=$OUT/guest-live-results.txt
RPC=$OUT/guest-rpc
BUNDLES=$OUT/guest-bundles
umask 077
mkdir -p "$OUT" "$SHOTS"
rm -rf "$RPC" "$BUNDLES" && mkdir -p "$RPC"

OWN_LINK=""
VIEWER_ID=""
TEST_PID=""
OPENED_PORTTY=0

# -e and // empty: a missing name is empty, never the word "null".
MAC=${GUEST_UI_MAC:-$(tailscale status --json | jq -er '.Self.DNSName // empty | rtrimstr(".")' || true)}
MAC=${MAC%.}
[ -n "$MAC" ] || { echo "this Mac is not on the tailnet" >&2; exit 1; }
SHORT=${MAC%%.*}

redact() {
  sed -l -E -e "s/$MAC/<this-mac>/g" -e "s/$SHORT/<this-mac>/g" \
    -e 's/[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.ts\.net/<magicdns>/g' -e 's/100\.[0-9]+\.[0-9]+\.[0-9]+/<tailnet-ip>/g' \
    -e 's/cap=[^&"[:space:]<]+/cap=<redacted>/g'
}

exec 3>&1  # the console, also from inside answer() (whose output goes to an RPC answer file)
result() { echo "PORTTY-UI|-|$1|$2|$3" | tee -a "$RESULTS" >&3; }

find_sock() { # the socket of a running portty process that answers the share API
  if [ -n "${PORTTY_SOCK:-}" ]; then echo "$PORTTY_SOCK"; return; fi
  local s
  # Read line by line: the daemon socket lives under "Application Support", so word splitting breaks the path.
  while IFS= read -r s; do
    curl -sS --max-time 3 --unix-socket "$s" http://portty/desktop/share 2>/dev/null | jq -e 'has("active")' > /dev/null 2>&1 &&
      { echo "$s"; return; }
  done < <(lsof -a -U -c '/^portty/i' -F n 2>/dev/null | sed -n 's|^n\(/.*\)|\1|p' | sort -u)
}

# share METHOD PATH [JSON]: prints the body; fails on a transport error or an HTTP status of 400 or more.
share() {
  local args=(-sS --max-time 10 --unix-socket "$SOCK" -X "$1" -w '\n%{http_code}') out code
  [ -n "${3:-}" ] && args+=(-H 'Content-Type: application/json' --data "$3")
  out=$(curl "${args[@]}" "http://portty$2" 2>&1) || { printf '%s' "$out"; return 1; }
  code=${out##*$'\n'}
  printf '%s' "${out%$'\n'*}"
  [[ $code =~ ^[23][0-9][0-9]$ ]]
}

own_share_active() { # the API reports an active share whose link is the one this run started
  local s
  [ -n "$OWN_LINK" ] || return 1
  s=$(share GET /desktop/share) || return 1
  jq -e --arg u "$OWN_LINK" '.active == true and .url == $u' <<<"$s" > /dev/null
}

no_share_active() {
  local s
  s=$(share GET /desktop/share) || return 1
  jq -e '.active != true' <<<"$s" > /dev/null
}

# shellcheck disable=SC2329 # called by the EXIT trap
stop_own_share() { # stops the share this run started and nothing else; any other share is left as it is
  if own_share_active; then
    if share DELETE /desktop/share > /dev/null; then echo "stopped this run's share"
    else echo "WARNING: could not stop the Share Desktop this run started; stop it in Portty on this Mac" >&3; fi
  elif [ -n "$OWN_LINK" ] && ! no_share_active; then
    # The API failed or now reports another share: never DELETE, but never stay silent either. fd 3 is the console,
    # even when refuse exits from inside answer() (whose output goes to an RPC answer file).
    echo "WARNING: a Share Desktop this run started may still be running; check Portty on this Mac" >&3
  fi
  OWN_LINK=""
  VIEWER_ID=""
  return 0
}
trap 'stop_own_share' EXIT
trap 'exit 130' INT TERM

refuse() { # row: the share is not this run's (or something else holds it): stop the tests, act on nothing
  result "$1" fail "the share is no longer the one this run started"
  [ -n "$TEST_PID" ] && kill "$TEST_PID" 2>/dev/null
  exit 2  # OWN_LINK stays: the EXIT trap stops the share only if the API still reports this run's link
}

already_running() {
  result 'GL*' na "a Share Desktop was already running; stop it and rerun"
  exit 2
}

state_unknown() { # the pre-start GET failed: a share may be running, so start nothing (never adopt the user's)
  result 'GL*' na "could not read the Share Desktop state; nothing was started"
  exit 2
}

start_share() { # pre-start check, then POST; sets OWN_LINK
  local s url
  s=$(share GET /desktop/share) || state_unknown
  jq -e '.active == true' <<<"$s" > /dev/null 2>&1 && already_running
  s=$(share POST /desktop/share) || true
  url=$(jq -r '.url // empty' <<<"$s" 2>/dev/null || true)
  if [ -z "$url" ] && grep -qi 'gui' <<<"$s" && [ "$OPENED_PORTTY" = 0 ]; then
    OPENED_PORTTY=1
    open -a Portty
    sleep 5
    s=$(share GET /desktop/share) || state_unknown
    jq -e '.active == true' <<<"$s" > /dev/null 2>&1 && already_running
    s=$(share POST /desktop/share) || true
    url=$(jq -r '.url // empty' <<<"$s" 2>/dev/null || true)
  fi
  [ -n "$url" ] || { result 'GL*' na "Portty window not running"; exit 2; }
  OWN_LINK=$url
}

# shellcheck disable=SC2016 # jq variables, not shell ones
matches_mac='ascii_downcase | rtrimstr(".") as $n | ($n == $full or $n == $short or ($n | split(".")[0]) == $short)'

# The newest pending request (or viewer, with kind "viewers") from this Mac's own node; its id is checked before use.
node_id() {
  local s
  s=$(share GET /desktop/share) || return 1
  jq -r --arg full "$MAC" --arg short "$SHORT" --arg kind "$1" \
    "[.[\$kind] // [] | .[] | select((.nodeName // \"\") | $matches_mac)] | last | .id // empty | tostring" <<<"$s" |
    grep -E '^[A-Za-z0-9_-]{1,80}$'
}

wait_node_id() { # kind: polls up to 10 s
  local i id
  for ((i = 0; i < 20; i++)); do
    id=$(node_id "$1") && { echo "$id"; return; }
    sleep 0.5
  done
  return 1
}

# One host-side request: `<row> <command> [args]`. Fixed list; request text is never evaluated by a shell.
answer() {
  local row=${1:-} cmd=${2:-} a=${3:-} b=${4:-} id
  [[ $row =~ ^GL[0-9]$ ]] || { echo "bad row"; return; }
  case "$cmd" in
    "link") echo "$OWN_LINK" ;;
    "admit" | "deny")
      own_share_active || refuse "$row"
      id=$(wait_node_id pending) || { echo "no request from this Mac"; return; }
      share POST "/desktop/share/requests/$id/$cmd" > /dev/null || { echo "$cmd failed"; return; }
      if [ "$cmd" = admit ]; then
        VIEWER_ID=$(wait_node_id viewers) || { VIEWER_ID=""; echo "admitted, no viewer listed"; return; }
      fi
      echo ok ;;
    "grant")
      own_share_active || refuse "$row"
      [[ $a =~ ^(control|none)$ && $b =~ ^(clipboard|none)$ ]] || { echo "bad grant"; return; }
      [ -n "$VIEWER_ID" ] || { echo "no viewer admitted by this run"; return; }
      share PUT "/desktop/share/viewers/$VIEWER_ID/rights" \
        "{\"control\":$([ "$a" = control ] && echo true || echo false),\"clipboard\":$([ "$b" = clipboard ] && echo true || echo false)}" \
        > /dev/null && echo ok || echo "grant failed" ;;
    "revoke")
      own_share_active || refuse "$row"
      [ -n "$VIEWER_ID" ] || { echo "no viewer admitted by this run"; return; }
      share DELETE "/desktop/share/viewers/$VIEWER_ID" > /dev/null && VIEWER_ID="" && echo ok || echo "revoke failed" ;;
    "stop")
      # Stopping twice is fine; a share that is not this run's is never stopped.
      if own_share_active; then stop_own_share > /dev/null; echo ok
      elif no_share_active; then echo ok
      else refuse "$row"; fi ;;
    "restart")
      if own_share_active; then stop_own_share > /dev/null
      elif ! no_share_active; then refuse "$row"; fi
      start_share  # the GET check again: exits 2 if any share is active now
      echo "$OWN_LINK" ;;  # the old link is now invalid
    "safari-open")
      own_share_active || refuse "$row"
      [ -n "${UDID:-}" ] || { echo "no simulator"; return; }
      xcrun simctl openurl "$UDID" "$OWN_LINK" && echo ok || echo "openurl failed" ;;
    *) echo "unknown request" ;;
  esac
}

serve() { # answer requests until the test process exits (harness mode: until $RPC/done appears)
  local req id words res
  while if [ -n "$TEST_PID" ]; then kill -0 "$TEST_PID" 2>/dev/null; else [ ! -e "$RPC/done" ]; fi; do
    for req in "$RPC"/req.*; do
      [ -e "$req" ] || continue
      id=${req##*/req.}
      read -r -a words < "$req" || true
      rm -f "$req"
      # Not a pipeline: answer runs in this shell, so OWN_LINK and VIEWER_ID persist and refuse can exit.
      answer "${words[@]:-}" > "$RPC/tmp-res.$id" 2>&1 || true
      mv "$RPC/tmp-res.$id" "$RPC/res.$id"
      case "${words[1]:-}" in "link" | "restart") res="<link>" ;; *) res=$(head -c 120 "$RPC/res.$id") ;; esac
      echo "HOST-REQUEST ${words[0]:-} ${words[1]:-} -> $res" | redact >> "$OUT/guest-rpc.log"
    done
    sleep 0.3
  done
}

udid_for() { # highest iOS runtime holding a device with this exact name
  xcrun simctl list devices available |
    awk -v name="$1" '/^-- iOS /{v=$3; next} /^-- /{v=""; next} v != "" && index($0, "    " name " (") == 1 {print v, $0}' |
    sort -V | tail -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/'
}

: > "$RESULTS"
: > "$OUT/guest-rpc.log"
SOCK=$(find_sock || true)
if [ -z "$SOCK" ]; then
  OPENED_PORTTY=1
  open -a Portty
  sleep 5
  SOCK=$(find_sock || true)
  [ -n "$SOCK" ] || { result 'GL*' na "Portty window not running"; exit 2; }
fi

if [ "$WHICH" = harness ]; then
  start_share
  serve
  rm -rf "$RPC"
  exit 0
fi

xcodebuild build-for-testing -project Portty.xcodeproj -scheme PorttyUITests \
  -destination "platform=iOS Simulator,id=$(udid_for "iPhone 17")" -derivedDataPath build/dd \
  -skipPackagePluginValidation CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- 2>&1 | redact > "$OUT/guest-build.log" ||
  { echo "build failed, see build/ui/guest-build.log" >&2; exit 1; }

run_device() { # label simulator-name [xcodebuild args]
  local label=$1 log watchdog
  UDID=$(udid_for "$2")
  shift 2
  [ -n "$UDID" ] || { echo "no $label simulator" >&2; return; }
  # A fresh share per device: the last one may list this node as admitted (GL8) or denied (GL7).
  stop_own_share > /dev/null
  start_share
  log=$OUT/guest-live-$label.log
  echo "== $label"
  xcrun simctl boot "$UDID" 2>/dev/null || true
  xcrun simctl bootstatus "$UDID" -b > /dev/null
  xcrun simctl ui "$UDID" appearance light
  # Test-runner environment: xcodebuild strips the TEST_RUNNER_ prefix. The Mac name reaches the tests as its first
  # label only (the app shows that name); they never print it.
  TEST_RUNNER_PORTTY_UI_GUEST_LIVE=1 TEST_RUNNER_PORTTY_UI_RPC=$RPC TEST_RUNNER_PORTTY_UI_MACNAME=$SHORT \
  TEST_RUNNER_PORTTY_UI_SHOTS=$SHOTS TEST_RUNNER_PORTTY_UI_SLOW=${UI_SLOW:-0} \
    caffeinate -i xcodebuild test-without-building -project Portty.xcodeproj -scheme PorttyUITests \
      -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build/dd -parallel-testing-enabled NO \
      -test-timeouts-enabled YES -default-test-execution-time-allowance 600 \
      -only-testing:PorttyUITests/GuestLiveUITests \
      -resultBundlePath "$BUNDLES/$label.xcresult" "$@" 2>&1 | redact > "$log" &
  TEST_PID=$!
  # Watchdog: a wedged Simulator cannot block the next device (UI_RUN_LIMIT seconds, default 30 min).
  ( sleep "${UI_RUN_LIMIT:-1800}"; pkill -f "xcodebuild test-without-building.*id=$UDID" && echo "WATCHDOG: stopped the $label run" >&2 ) &
  watchdog=$!
  serve
  wait "$TEST_PID" || true
  TEST_PID=""
  kill "$watchdog" 2>/dev/null || true
  rm -rf "$BUNDLES"
  xcrun simctl terminate "$UDID" com.apple.mobilesafari 2>/dev/null || true  # GL8's Safari page
  grep -a '^PORTTY-UI|' "$log" | tee -a "$RESULTS" || true
  grep -aE "error: |Test Case .*(passed|failed|skipped)|\\*\\* TEST" "$log" | sed -E 's/^.*(Test Case|error:)/\1/' | tail -20
}

case "$WHICH" in
  iphone) run_device iphone "iPhone 17" "$@" ;;
  ipad) run_device ipad "iPad Pro 11-inch (M5)" "$@" ;;
  both) run_device iphone "iPhone 17" "$@"; run_device ipad "iPad Pro 11-inch (M5)" "$@" ;;
  *) echo "usage: $0 [iphone|ipad|both|harness] [xcodebuild args]" >&2; exit 1 ;;
esac

rm -rf "$RPC"
grep -q '|fail|' "$RESULTS" && exit 1
[ -s "$RESULTS" ] || exit 1
exit 0
