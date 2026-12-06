#!/usr/bin/env bash
# SEC-02 source gate. Exits 1 and lists file:line for each violation, prints "SEC02 OK" otherwise.
# Swift under Portty/, PorttyKit/Sources/ and PorttyShare/:
#   1. a Logger call (any receiver ending in log or logger: log., Self.desktopLog., relayLogger. ...) with an
#      interpolation whose expression names cap, token, password, secret, authorization, payload, frame or url (any
#      case) and does not say `privacy: .private`; any os_log call (use Logger)
#   2. any print, debugPrint, NSLog or dump call
#   3. a raw error interpolated with `privacy: .public` (\(error ...), String(describing: error), localizedDescription);
#      the error's type name (String(describing: type(of: error))) is fine
#   4. isInspectable outside an `#if DEBUG` block
#   5. .textContentType(.password) or .newPassword under Portty/Desktop/
#   8. the unlock sheet (Portty/Desktop/DesktopUnlockSheet.swift): any content type (AutoFill, Save Password), a plain
#      TextField, or persistence (@AppStorage, @SceneStorage, UserDefaults)
# TypeScript under DesktopViewer/src/ (not src/upstream/, not tests):
#   6. any console. call
#   7. a bridge message type or event named log or console in src/bridge/ (and no such case in the Swift bridge decode)
#   9. src/stage/unlock.ts: browser storage (localStorage, sessionStorage, indexedDB, document.cookie)
# A line carrying `sec02-allow: <reason>` is exempt from every rule; the reason must not be empty.
# Comments count as matches on purpose. Logger calls are checked one line at a time (all of ours fit on one line).
# Usage: scripts/check-sec02.sh [--root DIR]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ $# -ge 1 ]; then
  [ "$1" = --root ] && [ $# -eq 2 ] || { echo "usage: $0 [--root DIR]" >&2; exit 2; }
  ROOT="$(cd "$2" && pwd)"
fi
cd "$ROOT"

SWIFT=()
for d in Portty PorttyKit/Sources PorttyShare; do [ -d "$d" ] && SWIFT+=("$d"); done

FAIL=0
report() { # report <label> <hits>
  [ -n "$2" ] || return 0
  echo "SEC02 VIOLATION: $1" >&2
  printf '%s\n' "$2" >&2
  FAIL=1
}
# Drops lines with a non-empty sec02-allow reason.
allowed() { grep -vE 'sec02-allow:[[:space:]]*[^[:space:]]' || true; }
swift_grep() { [ ${#SWIFT[@]} -gt 0 ] && grep -rnE --include='*.swift' "$@" "${SWIFT[@]}" 2>/dev/null || true; }

report "sec02-allow without a reason" "$( (swift_grep 'sec02-allow:[[:space:]]*$'
  [ -d DesktopViewer/src ] && grep -rnE 'sec02-allow:[[:space:]]*$' DesktopViewer/src 2>/dev/null) || true)"

# 1: walk each interpolation \( ... ) with balanced parentheses.
report "secret-named value logged without privacy: .private" "$(swift_grep '\b[A-Za-z_]*[Ll]og(ger)?\.(log|trace|debug|info|notice|warning|error|critical|fault)\(' | allowed | awk '
  {
    line = $0; rest = $0
    while ((i = index(rest, "\\(")) > 0) {
      rest = substr(rest, i + 2); depth = 1; expr = ""
      for (j = 1; j <= length(rest) && depth > 0; j++) {
        c = substr(rest, j, 1)
        if (c == "(") depth++
        else if (c == ")") depth--
        if (depth > 0) expr = expr c
      }
      if (tolower(expr) ~ /(cap|token|password|secret|authorization|payload|frame|url)/ && expr !~ /privacy: *\.private/) { print line; next }
    }
  }')"

# os_log's format arguments are not \( ) interpolations, so rule 1's walk cannot read them: refuse it outright.
report "os_log is not allowed (use Logger)" "$(swift_grep '\bos_log\(' | allowed)"

report "print, debugPrint, NSLog or dump" "$(swift_grep '(^|[^A-Za-z0-9_.])(print|debugPrint|NSLog|dump)\(' | allowed)"

report "raw error logged with privacy: .public" "$(swift_grep 'privacy: *\.public' | grep -E '\\\((error|err)\b|String\(describing: *(error|err)\)|localizedDescription' | allowed)"

# 4: track #if nesting; a line is DEBUG-only when some open frame is the positive `#if DEBUG` branch.
[ ${#SWIFT[@]} -gt 0 ] && while IFS= read -r f; do
  report "isInspectable outside #if DEBUG" "$(awk -v f="$f" '
    /^[[:space:]]*#if[[:space:]]/ { d++; s[d] = ($2 == "DEBUG" && (NF == 2 || $3 ~ /^\/\//)) ? 1 : 0; next }
    /^[[:space:]]*#(elseif|else)([[:space:]]|$)/ { s[d] = 0; next }
    /^[[:space:]]*#endif([[:space:]]|$)/ { d--; next }
    /isInspectable/ && !/sec02-allow:[[:space:]]*[^[:space:]]/ {
      ok = 0; for (k = 1; k <= d; k++) if (s[k]) ok = 1; if (!ok) print f ":" NR ": " $0 }' "$f")"
done < <(grep -rlE --include='*.swift' 'isInspectable' "${SWIFT[@]}" 2>/dev/null || true)

[ -d Portty/Desktop ] && report "password content type on a desktop field" \
  "$(grep -rnE --include='*.swift' '\.textContentType\(\.password\)|\.newPassword\b' Portty/Desktop | allowed)"

SHEET=Portty/Desktop/DesktopUnlockSheet.swift
[ -f "$SHEET" ] && report "unlock sheet sets a content type, uses a plain TextField or persists state" \
  "$(grep -nE 'textContentType|[^a-zA-Z]TextField\(|@AppStorage|@SceneStorage|UserDefaults' "$SHEET" | sed "s|^|$SHEET:|" | allowed)"

UNLOCK_TS=DesktopViewer/src/stage/unlock.ts
[ -f "$UNLOCK_TS" ] && report "browser storage in the page unlock path" \
  "$(grep -nE 'localStorage|sessionStorage|indexedDB|document\.cookie' "$UNLOCK_TS" | sed "s|^|$UNLOCK_TS:|" | allowed)"

if [ -d DesktopViewer/src ]; then
  report "console call in app-owned viewer code" "$(grep -rnE --include='*.ts' --exclude='*.test.ts' \
    --exclude-dir=upstream --exclude-dir=__tests__ '\bconsole\.' DesktopViewer/src | allowed)"
  [ -d DesktopViewer/src/bridge ] && report "bridge message that forwards logs" "$(grep -rnE --include='*.ts' \
    --exclude='*.test.ts' --exclude-dir=__tests__ "\b[te][[:space:]]*:[[:space:]]*['\"](log|console)['\"]" DesktopViewer/src/bridge | allowed)"
fi
[ -d PorttyKit/Sources/PorttyKit/Desktop ] && report "bridge decode accepts a log message" \
  "$(grep -rnE --include='*.swift' 'case[[:space:]]+"(log|console)"' PorttyKit/Sources/PorttyKit/Desktop | allowed)"

[ "$FAIL" -eq 0 ] || exit 1
echo "SEC02 OK"
