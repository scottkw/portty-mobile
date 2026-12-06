#!/usr/bin/env bash
# Guest flag-off gate (GUEST-06, CONTEXT D-20, RESEARCH Pitfall 3: check the artifact, not the setting). Builds the app
# for the iOS Simulator in Release twice, unsigned: flag on (default settings) into build/gf-on as the control, and flag
# off (GUEST_LINKS_CONDITION= GUEST_LINKS_EXCLUDE=PorttyShare.appex, as a review build) into build/gf-off. Then:
#   - the flag-on Portty.app has PlugIns/PorttyShare.appex and its binary contains every probed guest string
#     (otherwise the scan below would pass vacuously)
#   - the flag-off Portty.app contains no .appex anywhere
#   - the flag-off binary (and any dylib beside it) contains none of the probed guest strings
# Probed strings are guest-only UI copy longer than 15 bytes: Swift stores 15 bytes or fewer inline in code, where
# `strings` cannot see them ("Shared with You", "Dismiss Link", "Saved links" are covered by GuestFlagOffUITests GF2).
# "Waiting for approval at" is not probed: own-account desktop copy uses it too. The PorttyKit Keychain service name
# app.portty.mobile.guestlinks is not UI and is not probed. No host names are involved or printed.
# Prints the OK line at the end, or exits 1 naming each failure.
# Usage: scripts/check-guest-flag-off.sh
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build

GUEST_STRINGS=(
  "Open a Guest Link"
  "Got a Share Desktop link from someone?"
  "Delete All Guest Links"
  "Delete all guest links?"
  "A saved guest link can't be read"
  "Saved from the share sheet"
  "Exit Demo to connect."
  "Couldn't read a shared link"
  "Share it to Portty again."
  "This isn't a Portty Share Desktop link"
  "Opened elsewhere on this device"
  "You can now click and type on this Mac"
  "Disconnected while Portty was in the background"
  "The person at that Mac sees your name"
)

build() { # build <derived data dir> [extra build settings...]; echoes the .app path
  local dd=$1 log=build/${1##*/}-build.log
  shift
  xcodebuild build -project Portty.xcodeproj -scheme Portty -configuration Release \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$dd" -skipPackagePluginValidation \
    CODE_SIGNING_ALLOWED=NO "$@" > "$log" 2>&1 || { tail -30 "$log" >&2; exit 1; }
  echo "$dd/Build/Products/Release-iphonesimulator/Portty.app"
}

count() { # count <app> <string>: occurrences across the app binary and any dylib beside it
  local bin n=0
  for bin in "$1/Portty" "$1"/*.dylib; do
    [ -f "$bin" ] || continue
    # grep -c reads to the end: grep -q would stop early and pipefail would turn strings' SIGPIPE into "not found".
    n=$((n + $(strings -a "$bin" | grep -cF -- "$2" || true)))
  done
  echo "$n"
}

ON=$(build build/gf-on)
OFF=$(build build/gf-off GUEST_LINKS_CONDITION= GUEST_LINKS_EXCLUDE=PorttyShare.appex)
for app in "$ON" "$OFF"; do [ -f "$app/Portty" ] || { echo "no Release binary at $app/Portty" >&2; exit 1; }; done

FAIL=0
[ -d "$ON/PlugIns/PorttyShare.appex" ] || { echo "GUEST FLAG CONTROL: the flag-on app lacks PlugIns/PorttyShare.appex" >&2; FAIL=1; }
EXTS=$(find "$OFF" -name '*.appex')
[ -z "$EXTS" ] || { echo "GUEST FLAG VIOLATION: the flag-off app embeds ${EXTS//"$OFF/"/}" >&2; FAIL=1; }
for s in "${GUEST_STRINGS[@]}"; do
  [ "$(count "$ON" "$s")" -gt 0 ] || { echo "GUEST FLAG CONTROL: the flag-on binary lacks \"$s\" (scan would be vacuous)" >&2; FAIL=1; }
  [ "$(count "$OFF" "$s")" -eq 0 ] || { echo "GUEST FLAG VIOLATION: the flag-off binary contains \"$s\"" >&2; FAIL=1; }
done

[ "$FAIL" -eq 0 ] || exit 1
echo "${#GUEST_STRINGS[@]} guest strings and PorttyShare.appex present with the flag on, absent with it off"
echo "GUEST FLAG OFF OK"
