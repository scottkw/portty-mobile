#!/usr/bin/env bash
# The App Review build on freshly erased Simulators (plan 07-01, rows RC1 and RC2 of ReleaseComplianceUITests): builds
# the PorttyAppStore scheme in the AppStore configuration (no Diagnostics, no DEBUG hooks) and runs the two rows with no
# launch argument, so what passes is what a reviewer gets. Uses its own devices, "Portty Review iPhone" and "Portty
# Review iPad", created on the highest iOS runtime when missing, erased before each run and shut down after, so the
# Simulators other harnesses use are never touched. No Mac, tailnet or network is involved.
# Results: build/review/results.txt (a fresh file per run, apart from build/ui), logs: build/review/<device>.log.
# Usage: scripts/review-path-sim.sh [iphone|ipad|both]
set -euo pipefail
cd "$(dirname "$0")/.."

WHICH=${1:-both}
case "$WHICH" in iphone | ipad | both) ;; *) echo "usage: scripts/review-path-sim.sh [iphone|ipad|both]" >&2; exit 2 ;; esac

OUT=$PWD/build/review
mkdir -p "$OUT"
: > "$OUT/results.txt"
BOOTED=()
trap 'for u in ${BOOTED[@]+"${BOOTED[@]}"}; do xcrun simctl shutdown "$u" 2>/dev/null || true; done' EXIT

# The highest installed plain iOS runtime (not a device-specific variant such as iOS-27-2-iPhone19-4).
RT=$(xcrun simctl list runtimes -j | jq -r '[.runtimes[] | select(.isAvailable and (.identifier | test("SimRuntime[.]iOS-[0-9]+-[0-9]+$")))]
  | sort_by(.version | split(".") | map(tonumber)) | last | .identifier')
[ -n "$RT" ] && [ "$RT" != null ] || { echo "no iOS Simulator runtime installed" >&2; exit 1; }

review_device() { # review_device <name> <device type id>: echoes the udid of an erased, shut down device
  local udid
  udid=$(xcrun simctl list devices -j | jq -r --arg rt "$RT" --arg n "$1" '.devices[$rt] // [] | map(select(.name == $n)) | first | .udid // empty')
  [ -n "$udid" ] || udid=$(xcrun simctl create "$1" "$2" "$RT")
  xcrun simctl shutdown "$udid" 2> /dev/null || true
  xcrun simctl erase "$udid"
  echo "$udid"
}

run_device() { # run_device <label> <name> <device type id>
  local label=$1 udid log=$OUT/$1.log
  udid=$(review_device "$2" "$3")
  echo "== $label: $2"
  xcrun simctl boot "$udid"
  BOOTED+=("$udid")
  xcrun simctl bootstatus "$udid" -b > /dev/null
  xcrun simctl ui "$udid" appearance light
  local code=0
  xcodebuild test -project Portty.xcodeproj -scheme PorttyAppStore -configuration AppStore \
    -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build/dd-appstore-sim -skipPackagePluginValidation \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- -only-testing:PorttyUITests/ReleaseComplianceUITests > "$log" 2>&1 || code=$?
  grep -a '^PORTTY-UI|' "$log" | tee -a "$OUT/results.txt" || true
  grep -aE "error: |Test Case .*(passed|failed)|\\*\\* TEST" "$log" | sed -E 's/^.*(Test Case|error:)/\1/' | tail -10
  xcrun simctl shutdown "$udid" 2> /dev/null || true
  [ "$code" -eq 0 ] || { echo "$label: xcodebuild test failed (exit $code), see $log" >&2; return 1; }
}

STATUS=0
case "$WHICH" in iphone | both) run_device iPhone "Portty Review iPhone" com.apple.CoreSimulator.SimDeviceType.iPhone-17 || STATUS=1 ;; esac
case "$WHICH" in ipad | both) run_device iPad "Portty Review iPad" com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB || STATUS=1 ;; esac
exit "$STATUS"
