#!/usr/bin/env bash
# Desktop viewer bundle: build, gate and reproducibility check for Portty/Resources/Viewer/PorttyViewer.html.
#   build   pnpm install --frozen-lockfile, typecheck, test, vite build (DesktopViewer/), then write the single
#           HTML file to the bundle path with the stamp placeholder replaced by the source hash.
#   check   No Node. Exits 1 with reasons, prints "VIEWER BUNDLE OK" otherwise. Fails when:
#             - the bundle is missing
#             - its portty-viewer-source stamp differs from the current source hash (sources changed, no rebuild)
#             - there is not exactly one CSP meta, or its content is not exactly the pinned string (any widening fails)
#             - it contains ts.net, <script src=, a <link with href, the text desktop/check, fetch(, XMLHttpRequest,
#               EventSource, sendBeacon or new WebSocket
#             - it contains an http(s) or ws(s) URL other than www.w3.org (namespace URIs), or a tailnet IP (100.64/10)
#   verify  Rebuild into a temp directory and cmp against the committed bundle.
# The source hash: sha256 of the sorted "sha256  path" lines of every file `git ls-files --cached --others
# --exclude-standard DesktopViewer` lists (one function, used by build and check).
# Usage: scripts/viewer-bundle.sh [--root DIR] build|check|verify
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${1:-}" = --root ]; then
  [ $# -ge 2 ] || { echo "usage: $0 [--root DIR] build|check|verify" >&2; exit 2; }
  ROOT="$(cd "$2" && pwd)"
  shift 2
fi
[ $# -eq 1 ] || { echo "usage: $0 [--root DIR] build|check|verify" >&2; exit 2; }

BUNDLE="$ROOT/Portty/Resources/Viewer/PorttyViewer.html"
PLACEHOLDER="__PORTTY_VIEWER_SOURCE__"
CSP="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"

source_hash() {
  (cd "$ROOT" && git ls-files -z --cached --others --exclude-standard -- DesktopViewer \
    | LC_ALL=C sort -zu \
    | while IFS= read -r -d '' f; do if [ -f "$f" ]; then shasum -a 256 "$f"; fi; done \
    | shasum -a 256 | cut -d' ' -f1)
}

# stamp <built html> <out file>
stamp() {
  [ "$(grep -o "$PLACEHOLDER" "$1" | wc -l | tr -d ' ')" = 1 ] || { echo "viewer-bundle: stamp placeholder not found once in $1" >&2; exit 1; }
  mkdir -p "$(dirname "$2")"
  sed "s/$PLACEHOLDER/$(source_hash)/" "$1" > "$2"
}

case "$1" in
build)
  pnpm --dir "$ROOT/DesktopViewer" install --frozen-lockfile
  pnpm --dir "$ROOT/DesktopViewer" typecheck
  pnpm --dir "$ROOT/DesktopViewer" test
  pnpm --dir "$ROOT/DesktopViewer" exec vite build
  stamp "$ROOT/DesktopViewer/build/viewer/index.html" "$BUNDLE"
  echo "viewer-bundle: wrote ${BUNDLE#"$ROOT"/}"
  ;;
verify)
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  pnpm --dir "$ROOT/DesktopViewer" install --frozen-lockfile
  pnpm --dir "$ROOT/DesktopViewer" exec vite build --outDir "$TMP/out" --emptyOutDir
  stamp "$TMP/out/index.html" "$TMP/PorttyViewer.html"
  cmp "$TMP/PorttyViewer.html" "$BUNDLE" || { echo "VIEWER BUNDLE NOT REPRODUCIBLE: rebuild differs from ${BUNDLE#"$ROOT"/}" >&2; exit 1; }
  echo "VIEWER BUNDLE REPRODUCIBLE"
  ;;
check)
  [ -f "$BUNDLE" ] || { echo "VIEWER BUNDLE VIOLATION: ${BUNDLE#"$ROOT"/} is missing" >&2; exit 1; }
  FAIL=0
  bad() { echo "VIEWER BUNDLE VIOLATION: $1" >&2; FAIL=1; }

  got=$(sed -n 's/.*<meta name="portty-viewer-source" content="\([^"]*\)".*/\1/p' "$BUNDLE")
  want=$(source_hash)
  [ "$got" = "$want" ] || bad "stamp '$got' is not the source hash '$want' (run scripts/viewer-bundle.sh build)"

  [ "$(grep -o 'Content-Security-Policy' "$BUNDLE" | wc -l | tr -d ' ')" = 1 ] || bad "not exactly one Content-Security-Policy meta"
  csp=$(sed -n 's/.*<meta http-equiv="Content-Security-Policy" content="\([^"]*\)".*/\1/p' "$BUNDLE")
  [ "$csp" = "$CSP" ] || bad "CSP is '$csp', not the pinned '$CSP'"

  for s in 'ts.net' '<script src=' 'desktop/check' 'fetch(' 'XMLHttpRequest' 'EventSource' 'sendBeacon' 'new WebSocket'; do
    if grep -qF "$s" "$BUNDLE"; then bad "contains '$s'"; fi
  done
  if grep -qiE '<link[^>]*href' "$BUNDLE"; then bad "contains a <link> with href"; fi
  urls=$(grep -oiE '(https?|wss?)://[^"'"'"'`<> )]*' "$BUNDLE" | grep -viE '^https?://www\.w3\.org/' || true)
  [ -z "$urls" ] || bad "contains a remote URL: $(printf '%s ' $urls)"
  if grep -qE '(^|[^0-9.])100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}' "$BUNDLE"; then bad "contains a tailnet IP"; fi

  [ "$FAIL" -eq 0 ] || exit 1
  echo "VIEWER BUNDLE OK"
  ;;
*)
  echo "usage: $0 [--root DIR] build|check|verify" >&2
  exit 2
  ;;
esac
