#!/usr/bin/env bash
# Release binary gate (DESK-13, CONTEXT D-09 phase-end check). Builds the app from the Release configuration (what
# TestFlight and the App Store ship) and proves no code path in it loads a Mac URL or a file URL into a web view:
#   - the Portty binary (and any dylib beside it) contains none of DesktopWebView, loadRequest:, loadFileURL or /desktop/?cap=
#   - the bundled PorttyViewer.html inside that .app never names desktop/check
# Prints "RELEASE BINARY OK", or exits 1 naming what it found.
# Usage: scripts/check-release-binary.sh
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build
DD=build/dd-release
xcodebuild build -project Portty.xcodeproj -scheme Portty -configuration Release \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" -skipPackagePluginValidation \
  CODE_SIGNING_ALLOWED=NO > build/release-build.log 2>&1 || { tail -30 build/release-build.log >&2; exit 1; }

APP="$DD/Build/Products/Release-iphonesimulator/Portty.app"
[ -f "$APP/Portty" ] || { echo "no Release binary at $APP/Portty" >&2; exit 1; }
[ -f "$APP/PorttyViewer.html" ] || { echo "no PorttyViewer.html in $APP" >&2; exit 1; }

FAIL=0
# A Debug build splits code into Portty.debug.dylib; scan any dylib at the top of the .app too.
for bin in "$APP/Portty" "$APP"/*.dylib; do
  [ -f "$bin" ] || continue
  for needle in DesktopWebView 'loadRequest:' loadFileURL '/desktop/?cap='; do
    # grep -c reads to the end: grep -q would stop early and pipefail would turn strings' SIGPIPE into "not found".
    if [ "$(strings -a "$bin" | grep -cF -- "$needle" || true)" -gt 0 ]; then
      echo "RELEASE BINARY VIOLATION: ${bin#"$APP/"} contains $needle" >&2
      FAIL=1
    fi
  done
done
if grep -qF 'desktop/check' "$APP/PorttyViewer.html"; then
  echo "RELEASE BINARY VIOLATION: the bundled PorttyViewer.html names desktop/check" >&2
  FAIL=1
fi

[ "$FAIL" -eq 0 ] || exit 1
echo "RELEASE BINARY OK"
