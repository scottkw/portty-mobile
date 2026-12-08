#!/usr/bin/env bash
# Backend boundary gate. Exits 1 and lists file:line (never the line text) for each violation, prints "BOUNDARY OK" otherwise.
#   - URLSession / Network framework types only in Portty/Backend/LiveMacBackend.swift (the Macs) and
#     Portty/Backend/LiveTailscaleDirectory.swift (api.tailscale.com)
#   - WKWebView only in Portty/Diagnostics/DesktopWebView.swift (Debug-only spike tooling) and
#     Portty/Desktop/ViewerWebView.swift (bundled viewer)
#   - PorttyKit/Sources imports no UIKit, SwiftUI, WebKit or Network
#   - PorttyShare/ (the share extension) gets the networking, MagicDNS and web-view load scans: no networking at all
#   - no MagicDNS name in any .swift under Portty/, PorttyKit/Sources/ or PorttyShare/ (the host is a runtime setting).
#     One exemption: my-mac.tailnet.ts.net, the non-routable example name in the approved UI-SPEC copy.
#     Only that exact name passes; a longer name ending in it (a.my-mac.tailnet.ts.net) still fails.
# No Release build can load a Mac page or a file into a web view (DESK-13, CONTEXT D-09):
#   (a) a web view load of a URL request or file URL (.load(URLRequest, .load(request, loadFileURL) only in
#       Portty/Diagnostics/DesktopWebView.swift
#   (b) that file's first line is `#if DEBUG` and its last non-empty line `#endif`
#   (c) every other line under Portty/ naming DesktopWebView lies inside an `#if DEBUG` block
#   (d) the Mac page path (/desktop/?cap=, path "/desktop/") and the Mac page URL builders (desktopPageURL,
#       webTerminalURL) appear only inside `#if DEBUG` blocks under Portty/Diagnostics/
#   (e) Portty/Desktop/ViewerWebView.swift loads the bundled page: it has loadHTMLString( and PorttyViewer, and no .load(
#   (f) no Release build configuration in Portty.xcodeproj/project.pbxproj lists DEBUG in
#       SWIFT_ACTIVE_COMPILATION_CONDITIONS, and no AppStore configuration (the App Review build, CONTEXT D-01) lists
#       DEBUG or DIAGNOSTICS there (read only; DIAGNOSTICS stays legal in Release, the internal TestFlight build).
#       Also reads OTHER_SWIFT_FLAGS (-DDEBUG) and the multi-line array form, and fails if either configuration is missing.
#   (g) no tracked file names a real tailnet (*.ts.net) or tailnet IP; only the fake fixture names pass
# Comments count as matches on purpose: the rule is about the whole file.
# Usage: scripts/check-backend-boundary.sh [--root DIR]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ $# -ge 1 ]; then
  [ "$1" = --root ] && [ $# -eq 2 ] || { echo "usage: $0 [--root DIR]" >&2; exit 2; }
  ROOT="$(cd "$2" && pwd)"
fi

LIVE="Portty/Backend/LiveMacBackend.swift"
TAILSCALE="Portty/Backend/LiveTailscaleDirectory.swift"
DESKTOP_WEB="Portty/Diagnostics/DesktopWebView.swift"
VIEWER_WEB="Portty/Desktop/ViewerWebView.swift"

# Directories that do not exist under --root are skipped.
DIRS=()
for d in Portty PorttyKit/Sources PorttyShare; do [ -d "$ROOT/$d" ] && DIRS+=("$d"); done
# A fixture with no Swift directories still gets check (f) on its project file; scanning "." finds nothing there.
[ ${#DIRS[@]} -gt 0 ] || DIRS=(.)

FAIL=0
# scan <label> <regex> <allowed-relative-paths-separated-by-|-or-empty> <dir>...
# With IGNORE set (an awk ERE), a hit still counts only if the regex matches after removing IGNORE from the line.
scan() {
  local label=$1 regex=$2 allowed=$3
  shift 3
  local hits
  hits=$(cd "$ROOT" && grep -rnE --include='*.swift' "$regex" "$@" 2>/dev/null || true)
  [ -n "$allowed" ] && hits=$(printf '%s\n' "$hits" | grep -vE "^(${allowed//./\\.}):" || true)
  [ -n "${IGNORE:-}" ] && hits=$(printf '%s\n' "$hits" | awk -v ig="$IGNORE" -v re="$regex" '{ l = $0; gsub(ig, "", l); if (l ~ re) print }')
  if [ -n "$hits" ]; then
    echo "BOUNDARY VIOLATION: $label" >&2
    printf '%s\n' "$hits" | cut -d: -f1,2 >&2
    FAIL=1
  fi
}

scan "networking outside $LIVE and $TAILSCALE" '\b(URLSession|NWConnection|NWProtocolWebSocket|NWParameters)\b' "$LIVE|$TAILSCALE" "${DIRS[@]}"
[ -d "$ROOT/Portty" ] && scan "WKWebView outside $DESKTOP_WEB and $VIEWER_WEB" '\bWKWebView\b' "$DESKTOP_WEB|$VIEWER_WEB" Portty
[ -d "$ROOT/PorttyKit/Sources" ] && scan "UI, WebKit or Network import in PorttyKit/Sources" '^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]+(UIKit|SwiftUI|WebKit|Network)\b' "" PorttyKit/Sources
# [.] instead of \. so awk -v doesn't rewrite the escapes.
IGNORE='(^|[^A-Za-z0-9.-])my-mac[.]tailnet[.]ts[.]net' scan "MagicDNS name in source" '[A-Za-z0-9-][.]ts[.]net' "" "${DIRS[@]}"

fail() { # fail <label> <hits>
  [ -n "$2" ] || return 0
  echo "BOUNDARY VIOLATION: $1" >&2
  printf '%s\n' "$2" | cut -d: -f1,2 >&2
  FAIL=1
}
# outside_debug <ERE> <file>...: file:line for each matching line that no open `#if DEBUG` branch encloses.
outside_debug() {
  local re=$1
  shift
  [ $# -gt 0 ] || return 0
  (cd "$ROOT" && awk -v re="$re" '
    FNR == 1 { d = 0 }
    /^[[:space:]]*#if[[:space:]]/ { d++; s[d] = ($2 == "DEBUG" && (NF == 2 || $3 ~ /^\/\//)) ? 1 : 0; next }
    /^[[:space:]]*#(elseif|else)([[:space:]]|$)/ { s[d] = 0; next }
    /^[[:space:]]*#endif([[:space:]]|$)/ { d--; next }
    $0 ~ re { ok = 0; for (k = 1; k <= d; k++) if (s[k]) ok = 1; if (!ok) print FILENAME ":" FNR ": " $0 }' "$@")
}

# (a)
scan "web view request or file load outside $DESKTOP_WEB" '\.load\((URLRequest|request)|loadFileURL' "$DESKTOP_WEB" "${DIRS[@]}"
# (b)
if [ -f "$ROOT/$DESKTOP_WEB" ]; then
  [ "$(head -1 "$ROOT/$DESKTOP_WEB")" = "#if DEBUG" ] && [ "$(grep -v '^[[:space:]]*$' "$ROOT/$DESKTOP_WEB" | tail -1)" = "#endif" ] ||
    fail "$DESKTOP_WEB is not wholly inside #if DEBUG ... #endif" "$DESKTOP_WEB"
fi
if [ -d "$ROOT/Portty" ]; then
  # (c)
  REFS=()
  while IFS= read -r f; do [ "$f" = "$DESKTOP_WEB" ] || REFS+=("$f"); done < <(cd "$ROOT" && grep -rlE --include='*.swift' '\bDesktopWebView\b' Portty || true)
  [ ${#REFS[@]} -eq 0 ] || fail "DesktopWebView named outside #if DEBUG" "$(outside_debug 'DesktopWebView' "${REFS[@]}")"
  # (d)
  PAGE='desktop/[?]cap=|path: *"/desktop/"|desktopPageURL|webTerminalURL'
  fail "Mac page path or URL builder outside Portty/Diagnostics" \
    "$(cd "$ROOT" && grep -rnE --include='*.swift' "$PAGE" Portty | grep -v '^Portty/Diagnostics/' || true)"
  DIAG=()
  while IFS= read -r f; do DIAG+=("$f"); done < <(cd "$ROOT" && grep -rlE --include='*.swift' "$PAGE" Portty/Diagnostics 2>/dev/null || true)
  [ ${#DIAG[@]} -eq 0 ] || fail "Mac page path or URL builder outside #if DEBUG" "$(outside_debug "$PAGE" "${DIAG[@]}")"
fi
# (e)
if [ -f "$ROOT/$VIEWER_WEB" ]; then
  grep -q 'loadHTMLString(' "$ROOT/$VIEWER_WEB" && grep -q 'PorttyViewer' "$ROOT/$VIEWER_WEB" ||
    fail "$VIEWER_WEB does not load the bundled PorttyViewer string" "$VIEWER_WEB"
  fail "$VIEWER_WEB loads something other than the bundled string" "$(grep -n '\.load(' "$ROOT/$VIEWER_WEB" | sed "s|^|$VIEWER_WEB:|" || true)"
fi
# (f)
PBX="Portty.xcodeproj/project.pbxproj"
cond_scan() { # cond_scan <mode> <regex>: SWIFT_ACTIVE_COMPILATION_CONDITIONS / OTHER_SWIFT_FLAGS of <mode> blocks matching <regex>
  # A setting runs to its ";", so the multi-line array form ( "$(inherited)", DEBUG, ) counts; -DX in the flags counts as X.
  awk -v f="$PBX" -v want="$1" -v re="$2" '
    /\/\* Release \*\/ = \{/ { m = "Release" } /\/\* AppStore \*\/ = \{/ { m = "AppStore" } /\/\* Debug \*\/ = \{/ { m = "" }
    /^\t\t\};/ { m = "" }
    m == want && !cap && /(SWIFT_ACTIVE_COMPILATION_CONDITIONS|OTHER_SWIFT_FLAGS)[[:space:]]*=/ { cap = 1; at = NR; txt = "" }
    cap { txt = txt " " $0; if ($0 ~ /;/) { cap = 0; gsub(/-D/, " ", txt); if (txt ~ re) print f ":" at } }' "$ROOT/$PBX"
}
if [ -f "$ROOT/$PBX" ]; then
  # A renamed configuration would leave nothing to scan, so both must exist.
  for mode in Release AppStore; do
    grep -qF "/* $mode */ = {" "$ROOT/$PBX" || fail "no $mode build configuration to check" "$PBX"
  done
  fail "DEBUG in a Release build configuration" "$(cond_scan Release '(^|[^A-Za-z_])DEBUG([^A-Za-z_]|$)')"
  fail "DEBUG or DIAGNOSTICS in an AppStore build configuration" "$(cond_scan AppStore '(^|[^A-Za-z_])(DEBUG|DIAGNOSTICS)([^A-Za-z_]|$)')"
fi

# (g) Tracked files carry no real tailnet name or tailnet IP. Allowed: the fake tailnets used in docs and test
# fixtures, and the 100.64.0.x fixture range plus Tailscale's well-known 100.100.100.100. Locations only.
if git -C "$ROOT" rev-parse --is-inside-work-tree > /dev/null 2>&1; then
  FAKE_NETS='tailnet|tail1234|tail0000|example|evil|studio|c|xxx'
  fail "real tailnet name in a tracked file" "$(git -C "$ROOT" grep -noIE '[A-Za-z0-9-]+[.]ts[.]net' |
    grep -vE "(^|[.:])($FAKE_NETS)[.]ts[.]net$" || true)"
  fail "tailnet IP outside the fixture range in a tracked file" "$(git -C "$ROOT" grep -noIE \
    '(^|[^0-9.])100[.](6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])[.][0-9]+[.][0-9]+' |
    grep -vE ':[^0-9]?100[.](64[.]0[.][0-9]+|100[.]100[.]100|127[.]255[.]255)$' || true)"
fi

[ "$FAIL" -eq 0 ] || exit 1
echo "BOUNDARY OK"
