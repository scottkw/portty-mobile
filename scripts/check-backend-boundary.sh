#!/usr/bin/env bash
# Backend boundary gate. Exits 1 and lists file:line for each violation, prints "BOUNDARY OK" otherwise.
#   - URLSession / Network framework types only in Portty/Backend/LiveMacBackend.swift (the Macs) and
#     Portty/Backend/LiveTailscaleDirectory.swift (api.tailscale.com)
#   - WKWebView only in Portty/Diagnostics/DesktopWebView.swift and Portty/Desktop/ViewerWebView.swift (bundled viewer)
#   - PorttyKit/Sources imports no UIKit, SwiftUI, WebKit or Network
#   - no MagicDNS name in any .swift under Portty/ or PorttyKit/Sources/ (the host is a runtime setting).
#     One exemption: my-mac.tailnet.ts.net, the non-routable example name in the approved UI-SPEC copy.
#     Only that exact name passes; a longer name ending in it (a.my-mac.tailnet.ts.net) still fails.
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
for d in Portty PorttyKit/Sources; do [ -d "$ROOT/$d" ] && DIRS+=("$d"); done
[ ${#DIRS[@]} -gt 0 ] || { echo "BOUNDARY OK"; exit 0; }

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
    printf '%s\n' "$hits" >&2
    FAIL=1
  fi
}

scan "networking outside $LIVE and $TAILSCALE" '\b(URLSession|NWConnection|NWProtocolWebSocket|NWParameters)\b' "$LIVE|$TAILSCALE" "${DIRS[@]}"
[ -d "$ROOT/Portty" ] && scan "WKWebView outside $DESKTOP_WEB and $VIEWER_WEB" '\bWKWebView\b' "$DESKTOP_WEB|$VIEWER_WEB" Portty
[ -d "$ROOT/PorttyKit/Sources" ] && scan "UI, WebKit or Network import in PorttyKit/Sources" '^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]+(UIKit|SwiftUI|WebKit|Network)\b' "" PorttyKit/Sources
# [.] instead of \. so awk -v doesn't rewrite the escapes.
IGNORE='(^|[^A-Za-z0-9.-])my-mac[.]tailnet[.]ts[.]net' scan "MagicDNS name in source" '[A-Za-z0-9-][.]ts[.]net' "" "${DIRS[@]}"

[ "$FAIL" -eq 0 ] || exit 1
echo "BOUNDARY OK"
