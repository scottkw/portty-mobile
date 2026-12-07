#!/usr/bin/env bash
# Seeded-violation self-test of scripts/check-release-build.sh (CONTEXT D-03 and Discretion: each check fails on a seeded
# violation). Takes a clean unsigned AppStore build, copies its Portty.app per case, seeds exactly one violation and
# requires exit 1 plus that case's violation label. Two benign cases must still pass. Never run against a signed artifact.
# Usage: scripts/test-check-release-build.sh <clean AppStore .xcarchive or .app>
# Prints "SELF-TEST OK (<n> seeded violations caught, <m> benign cases passed)", or exits 1 naming the case.
set -euo pipefail

cd "$(dirname "$0")/.."
AUDIT=$PWD/scripts/check-release-build.sh
[ $# -eq 1 ] || { echo "usage: scripts/test-check-release-build.sh <clean AppStore .xcarchive or .app>" >&2; exit 2; }
case "${1%/}" in
  *.xcarchive) CLEAN=${1%/}/Products/Applications/Portty.app ;;
  *.app) CLEAN=${1%/} ;;
  *) echo "usage: scripts/test-check-release-build.sh <clean AppStore .xcarchive or .app>" >&2; exit 2 ;;
esac
[ -f "$CLEAN/Portty" ] || { echo "no Portty.app in $1" >&2; exit 2; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
CAUGHT=0 BENIGN=0

# append <app> <needle>: make `strings -a` list <needle> as its own string. Appending bytes past the end of the Mach-O
# is not scanned, so overwrite the start of an existing long C string with the needle and a NUL (the copy is never run).
append() {
  python3 -I - "$1/Portty" "$2" << 'PY'
import re, subprocess, sys
path, needle = sys.argv[1], sys.argv[2].encode()
orig = open(path, "rb").read()
for m in re.finditer(rb"[\x20-\x7e]{%d,}" % (len(needle) + 8), orig):
    if m.group().startswith((b"$s", b"_$s")):
        continue
    data = bytearray(orig)
    data[m.start():m.start() + len(needle) + 1] = needle + b"\0"
    open(path, "wb").write(data)
    if needle.decode() in subprocess.run(["strings", "-a", path], capture_output=True, text=True).stdout.splitlines():
        sys.exit(0)
sys.exit("could not place the needle where strings sees it")
PY
}

# run_case <name> <expected label | OK> <seed function>: a fresh copy, one seed, one audit run
run_case() {
  local name=$1 want=$2 seed=$3 app="$WORK/case/Portty.app" out="$WORK/out.txt" code=0
  rm -rf "$WORK/case"
  mkdir -p "$WORK/case"
  cp -R "$CLEAN" "$app"
  "$seed" "$app"
  "$AUDIT" "$app" > "$out" 2>&1 || code=$?
  if [ "$want" = OK ]; then
    { [ "$code" -eq 0 ] && grep -q 'RELEASE BUILD OK' "$out"; } || { echo "SELF-TEST FAIL: benign case '$name' did not pass (exit $code)" >&2; cat "$out" >&2; exit 1; }
    BENIGN=$((BENIGN + 1))
  else
    { [ "$code" -eq 1 ] && grep -q "RELEASE BUILD VIOLATION: $want:" "$out"; } || { echo "SELF-TEST FAIL: case '$name' was not caught with label $want (exit $code)" >&2; cat "$out" >&2; exit 1; }
    CAUGHT=$((CAUGHT + 1))
  fi
}

# The untouched copy must pass first, or every case below proves nothing.
run_case untouched OK :

# The shortest Diagnostics type name of four or more characters (`strings` ignores shorter runs): a generic name.
GENERIC=$("$AUDIT" --needles | grep -E '^[A-Za-z0-9_]{4,}$' | awk '{print length($0), $0}' | sort -n | head -1 | cut -d' ' -f2)
[ -n "$GENERIC" ] || { echo "SELF-TEST FAIL: no generic Diagnostics needle derived" >&2; exit 1; }

seed_diag() { append "$1" DiagnosticsView; }
seed_generic() { append "$1" "$GENERIC"; }
seed_uitest() { append "$1" -uitest-reset; }
seed_nomanifest() { rm "$1/PrivacyInfo.xcprivacy"; }
seed_tracking() { plutil -replace NSPrivacyTracking -bool true "$1/PrivacyInfo.xcprivacy"; }
seed_notimestamp() { # drop FileTimestamp while the binary still imports _fstat
  plutil -replace NSPrivacyAccessedAPITypes -json '[{"NSPrivacyAccessedAPIType":"NSPrivacyAccessedAPICategoryUserDefaults","NSPrivacyAccessedAPITypeReasons":["CA92.1"]}]' "$1/PrivacyInfo.xcprivacy"
}
seed_encryption() { plutil -replace ITSAppUsesNonExemptEncryption -bool true "$1/Info.plist"; }
seed_version() { plutil -replace CFBundleShortVersionString -string 0.1.0 "$1/Info.plist"; }
seed_fullscreen() { plutil -replace UIRequiresFullScreen -bool true "$1/Info.plist"; }
seed_ats() { plutil -insert NSAppTransportSecurity -json '{"NSAllowsArbitraryLoads":true}' "$1/Info.plist"; }
seed_url() { append "$1" 'https://example.invalid/page'; }
seed_interim() { append "$1" '/desktop/?cap='; }
seed_plugins() { mkdir -p "$1/PlugIns/PorttyShare.appex"; }
seed_guest() { append "$1" "$(sed -n '/^GUEST_STRINGS=(/,/^)/p' scripts/check-guest-flag-off.sh | grep -oE '"[^"]*"' | head -1 | tr -d '"')"; }
seed_p12() { : > "$1/Portty.p12"; }
seed_users() { append "$1" /Users/someone/project; }
seed_inside() { append "$1" "Z${GENERIC}Z"; } # the generic name inside a longer identifier
seed_https_ok() { append "$1" 'https://api.tailscale.com/api/v2/tailnet'; } # extends an allowlisted prefix

run_case "Diagnostics needle" diagnostics seed_diag
run_case "generic-name Diagnostics needle ($GENERIC)" diagnostics seed_generic
run_case "uitest launch argument" diagnostics seed_uitest
run_case "manifest deleted" manifest seed_nomanifest
run_case "tracking enabled" manifest seed_tracking
run_case "FileTimestamp not declared" requiredreason seed_notimestamp
run_case "encryption flag true" plist seed_encryption
run_case "wrong version" plist seed_version
run_case "UIRequiresFullScreen true" plist seed_fullscreen
run_case "ATS exception" plist seed_ats
run_case "https URL off the allowlist" remoteui seed_url
run_case "interim page path" remoteui seed_interim
run_case "PlugIns with guest links off" guestoff seed_plugins
run_case "guest-only string" guestoff seed_guest
run_case "signing material" artifacts seed_p12
run_case "personal path" artifacts seed_users
run_case "generic name inside a longer identifier" OK seed_inside
run_case "allowlisted URL prefix" OK seed_https_ok

echo "SELF-TEST OK ($CAUGHT seeded violations caught, $BENIGN benign cases passed)"
