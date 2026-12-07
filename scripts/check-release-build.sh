#!/usr/bin/env bash
# Release build audit (STORE-04, CONTEXT D-03). Reads a built artifact, changes nothing, and fails naming the check on:
#   diagnostics  a Diagnostics type, the diagnostics-autorun flag or a -uitest- launch argument in the binary (or a dylib
#                beside it); needles come from the source tree at run time and each must match as a whole identifier
#   manifest     PrivacyInfo.xcprivacy missing at the app root, not valid, or NSPrivacyTracking not false
#   plist        ITSAppUsesNonExemptEncryption not false, or CFBundleShortVersionString not EXPECT_VERSION (default 1.0.0)
# Usage: scripts/check-release-build.sh <Portty.ipa | Portty.xcarchive | Portty.app>
# Exit 0 and "RELEASE BUILD OK" only after every check ran; exit 1 on a violation (RELEASE BUILD VIOLATION: <check>: ...
# on stderr); exit 2 on no argument or an unsupported path. Prints check names and matched needles, never file content.
set -euo pipefail

cd "$(dirname "$0")/.."

usage() {
  echo "usage: scripts/check-release-build.sh <Portty.ipa | Portty.xcarchive | Portty.app>" >&2
  exit 2
}
[ $# -eq 1 ] || usage
IN=${1%/}
EXPECT_VERSION=${EXPECT_VERSION:-1.0.0}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
case "$IN" in
  *.ipa)
    [ -f "$IN" ] || usage
    unzip -q "$IN" -d "$WORK/ipa"
    APP=$WORK/ipa/Payload/Portty.app
    ;;
  *.xcarchive)
    [ -d "$IN" ] || usage
    APP=$IN/Products/Applications/Portty.app
    ;;
  *.app)
    [ -d "$IN" ] || usage
    APP=$IN
    ;;
  *) usage ;;
esac
[ -f "$APP/Portty" ] || { echo "RELEASE BUILD VIOLATION: input: no Portty.app with a Portty binary in $IN" >&2; exit 1; }

FAIL=0
fail() { # fail <check> <detail>
  echo "RELEASE BUILD VIOLATION: $1: $2" >&2
  FAIL=1
}
plist() { # plist <file> <key>: the raw value, or empty when the key is absent
  plutil -extract "$2" raw -o - "$1" 2>/dev/null || true
}

# The binary plus any dylib at the top of the app (a Debug build splits its code into Portty.debug.dylib).
BINS=("$APP/Portty")
for f in "$APP"/*.dylib; do [ -f "$f" ] && BINS+=("$f"); done

# --- diagnostics ---
# Needles: every top-level type declared under Portty/Diagnostics, the names of the known spike views, the autorun flag
# and every -uitest- launch argument written in the source (full name, so the bare prefix is never a needle).
# A Diagnostics type whose name a shipped file declares too (TerminalHost) cannot be told apart by name; it is dropped.
DECL='(struct|class|enum|actor)[[:space:]]+[A-Za-z_][A-Za-z0-9_]*'
find Portty PorttyKit/Sources -name '*.swift' -not -path 'Portty/Diagnostics/*' -print0 | xargs -0 grep -hoE "\\b$DECL" | awk '{print $NF}' | sort -u > "$WORK/shipped-types.txt"
{
  grep -hoE "^((private|fileprivate|public|internal|final|@[A-Za-z]+)[[:space:]]+)*$DECL" Portty/Diagnostics/*.swift | awk '{print $NF}' | sort -u | grep -vxFf "$WORK/shipped-types.txt" || true
  printf '%s\n' DiagnosticsView DiagnosticsModel TerminalSpikeView DesktopWebView diagnostics-autorun
  grep -rhoE '"-uitest-[a-z0-9-]+"' Portty | tr -d '"'
} | sort -u > "$WORK/needles.txt"
[ "$(wc -l < "$WORK/needles.txt")" -ge 10 ] || { echo "RELEASE BUILD VIOLATION: diagnostics: needle list came out near empty; the check would pass vacuously" >&2; exit 1; }
for bin in "${BINS[@]}"; do
  strings -a "$bin" > "$WORK/strings.txt"
  # -w: a hit must not touch a letter, digit or underscore. -c style `|| true`: grep exits 1 on no match, fatal under pipefail.
  for needle in $(grep -owFf "$WORK/needles.txt" "$WORK/strings.txt" | sort -u || true); do
    fail diagnostics "${bin#"$APP/"} contains $needle"
  done
done

# --- manifest ---
MANIFEST=$APP/PrivacyInfo.xcprivacy
if [ ! -f "$MANIFEST" ]; then
  fail manifest "PrivacyInfo.xcprivacy is missing from the app root"
elif ! plutil -lint "$MANIFEST" > /dev/null 2>&1; then
  fail manifest "PrivacyInfo.xcprivacy is not a valid property list"
elif [ "$(plist "$MANIFEST" NSPrivacyTracking)" != false ]; then
  fail manifest "NSPrivacyTracking is not false"
fi

# --- plist ---
INFO=$APP/Info.plist
[ "$(plist "$INFO" ITSAppUsesNonExemptEncryption)" = false ] || fail plist "ITSAppUsesNonExemptEncryption is not false"
[ "$(plist "$INFO" CFBundleShortVersionString)" = "$EXPECT_VERSION" ] || fail plist "CFBundleShortVersionString is not $EXPECT_VERSION"

[ "$FAIL" -eq 0 ] || exit 1
echo "RELEASE BUILD OK"
