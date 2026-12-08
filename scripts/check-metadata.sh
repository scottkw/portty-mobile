#!/usr/bin/env bash
# App Store metadata gate (STORE-04, STORE-05). Exits 1 with "METADATA VIOLATION: <rule>: <file>" lines, prints
# "METADATA OK" otherwise. Reads AppStore/metadata/en-US (fields.txt KEY=value, description.txt, review-notes.txt,
# answers.md) and AppStore/review. Rules:
#   - required non-empty: NAME SUBTITLE KEYWORDS SUPPORT_URL PRIVACY_URL COPYRIGHT PRIMARY_CATEGORY, description.txt,
#     review-notes.txt (a missing file counts as empty); PROMOTIONAL_TEXT and MARKETING_URL may be empty
#   - characters (Unicode code points, as App Store Connect counts them): NAME 2-30, SUBTITLE <= 30,
#     PROMOTIONAL_TEXT <= 170, description <= 4000; bytes: KEYWORDS <= 100, review-notes.txt <= 4000
#   - no character outside the Basic Multilingual Plane and no combining mark, so code points equal what a reader sees
#   - KEYWORDS names no word of NAME, nor Tailscale or Apple (Apple: no app or company names in keywords)
#   - the *_URL fields start with https://portty.app (fields only: the evidence-video link in the notes is elsewhere)
#   - no name from AppStore/banned-names.txt (case-insensitive, whole word), MagicDNS name, tailnet IP, email address
#     or /Users/ path in any file under the two folders
#   - no line in fields.txt or description.txt naming Duo with tested, verified or certified
#   - review-notes.txt contains Tailscale, Portty, portty.app, Try Demo Mode and "Simulator only", and no line starting
#     with Username, Password or Account
#   - --final: no unfilled [A-Z][A-Z_]*_PENDING token in the two folders
# --self-test seeds one violation per rule into copies of AppStore/ and requires each to fail with its label.
# Usage: scripts/check-metadata.sh [--final|--self-test] [--root DIR]
set -euo pipefail

SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE=lint
while [ $# -gt 0 ]; do
  case "$1" in
    --final) MODE=final ;;
    --self-test) MODE=selftest ;;
    --root) [ $# -ge 2 ] || { echo "usage: $0 [--final|--self-test] [--root DIR]" >&2; exit 2; }; ROOT="$(cd "$2" && pwd)"; shift ;;
    *) echo "usage: $0 [--final|--self-test] [--root DIR]" >&2; exit 2 ;;
  esac
  shift
done

if [ "$MODE" = selftest ]; then
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  fresh() { rm -rf "$TMP/c"; mkdir -p "$TMP/c"; cp -R "$ROOT/AppStore" "$TMP/c/"; M="$TMP/c/AppStore/metadata/en-US"; }
  fill_tokens() { find "$TMP/c/AppStore" -type f -exec perl -pi -e 's/[A-Z][A-Z_]*_PENDING/filled/g' {} +; }
  fresh
  "$SELF" --root "$TMP/c" > "$TMP/out" 2>&1 || { echo "SELF-TEST FAILED: the untouched copy does not pass" >&2; cat "$TMP/out" >&2; exit 1; }
  # The pending rule must bite only on pending tokens: with every token filled, --final passes.
  fill_tokens
  "$SELF" --final --root "$TMP/c" > "$TMP/out" 2>&1 || { echo "SELF-TEST FAILED: --final fails with every token filled" >&2; cat "$TMP/out" >&2; exit 1; }
  N=0
  setfield() { K=$1 V=$2 perl -pi -e 's/^\Q$ENV{K}\E=.*/$ENV{K}=$ENV{V}/' "$M/fields.txt"; }
  # seed <label> <mode> <mutation...>: run the mutation on a fresh copy and require exit 1 naming the label.
  seed() {
    local label=$1 mode=$2 rc=0
    shift 2
    fresh
    "$@"
    if [ "$mode" = final ]; then "$SELF" --final --root "$TMP/c" > "$TMP/out" 2>&1 || rc=$?; else "$SELF" --root "$TMP/c" > "$TMP/out" 2>&1 || rc=$?; fi
    if [ "$rc" -ne 1 ] || ! grep -qF "METADATA VIOLATION: $label" "$TMP/out"; then
      echo "SELF-TEST FAILED: seeded \"$label\" not caught (exit $rc)" >&2; cat "$TMP/out" >&2; exit 1
    fi
    N=$((N + 1))
  }
  long_name() { setfield NAME "$(printf 'P%.0s' $(seq 31))"; }
  wide_keywords() { setfield KEYWORDS "$(printf '\xc3\xa9%.0s' $(seq 60))"; }
  empty_description() { : > "$M/description.txt"; }
  missing_notes() { rm "$M/review-notes.txt"; }
  banned_in_description() { echo "Works well with $(grep -v '^#' "$TMP/c/AppStore/banned-names.txt" | grep -v '^$' | head -1)." >> "$M/description.txt"; }
  email_in_notes() { printf '\nContact %s@%s\n' reviewer example.com >> "$M/review-notes.txt"; }
  magicdns_in_notes() { printf '\nMac: %s.%s.%s.net\n' my-mac tailnet ts >> "$M/review-notes.txt"; }
  ip_in_notes() { printf '\nMac at %d.%d.%d.%d\n' 100 64 0 1 >> "$M/review-notes.txt"; }
  path_in_answers() { printf '\nSee /%s/someone/notes\n' Users >> "$M/answers.md"; }
  duo_claim() { echo "Tested on iPhone Duo." >> "$M/description.txt"; }
  emoji_promo() { setfield PROMOTIONAL_TEXT "$(printf 'Your Mac \xf0\x9f\x9a\x80')"; }
  combining_subtitle() { setfield SUBTITLE "$(printf 'Cafe\xcc\x81')"; }
  tailscale_keyword() { setfield KEYWORDS "terminal,tailscale"; }
  foreign_url() { setfield SUPPORT_URL "https://example.com/support"; }
  notes_without_demo() { perl -pi -e 's/Try Demo Mode/Try the demo/g' "$M/review-notes.txt"; }
  long_notes() { printf 'x%.0s' $(seq 4001) >> "$M/review-notes.txt"; }
  account_line() { printf '\nPassword: none\n' >> "$M/review-notes.txt"; }
  pending_token() { fill_tokens; echo "Status: SAMPLE_PENDING" >> "$M/answers.md"; }
  seed "NAME length" lint long_name
  seed "KEYWORDS bytes" lint wide_keywords
  seed "required file empty: description.txt" lint empty_description
  seed "required file empty: review-notes.txt" lint missing_notes
  seed "third-party product name" lint banned_in_description
  seed "email address" lint email_in_notes
  seed "MagicDNS name" lint magicdns_in_notes
  seed "tailnet IP" lint ip_in_notes
  seed "/Users/ path" lint path_in_answers
  seed "Duo hardware-testing claim" lint duo_claim
  seed "character outside the BMP or combining mark" lint emoji_promo
  seed "character outside the BMP or combining mark" lint combining_subtitle
  seed "KEYWORDS names an app or company" lint tailscale_keyword
  seed "URL not on https://portty.app" lint foreign_url
  seed "review notes missing \"Try Demo Mode\"" lint notes_without_demo
  seed "review-notes.txt bytes" lint long_notes
  seed "account line in review notes" lint account_line
  seed "unfilled pending token" final pending_token
  echo "SELF-TEST OK ($N seeded violations caught)"
  exit 0
fi

EN="AppStore/metadata/en-US"
FIELDS="$ROOT/$EN/fields.txt"
DESC="$ROOT/$EN/description.txt"
NOTES="$ROOT/$EN/review-notes.txt"
BANNED="$ROOT/AppStore/banned-names.txt"
FAIL=0
fail() { echo "METADATA VIOLATION: $1: $2" >&2; FAIL=1; }
field() { [ -f "$FIELDS" ] && sed -n "s/^$1=//p" "$FIELDS" | head -1 || true; }
chars() { printf '%s' "$1" | LC_ALL=en_US.UTF-8 wc -m | tr -d ' '; }

for k in NAME SUBTITLE KEYWORDS SUPPORT_URL PRIVACY_URL COPYRIGHT PRIMARY_CATEGORY; do
  [ -n "$(field $k)" ] || fail "required field empty: $k" "$EN/fields.txt"
done
for f in description.txt review-notes.txt; do
  [ -s "$ROOT/$EN/$f" ] && grep -q '[^[:space:]]' "$ROOT/$EN/$f" || fail "required file empty: $f" "$EN/$f"
done

n=$(chars "$(field NAME)"); { [ "$n" -ge 2 ] && [ "$n" -le 30 ]; } || fail "NAME length ($n, 2-30 characters)" "$EN/fields.txt"
n=$(chars "$(field SUBTITLE)"); [ "$n" -le 30 ] || fail "SUBTITLE length ($n, at most 30 characters)" "$EN/fields.txt"
n=$(chars "$(field PROMOTIONAL_TEXT)"); [ "$n" -le 170 ] || fail "PROMOTIONAL_TEXT length ($n, at most 170 characters)" "$EN/fields.txt"
if [ -f "$DESC" ]; then n=$(chars "$(cat "$DESC")"); [ "$n" -le 4000 ] || fail "description length ($n, at most 4000 characters)" "$EN/description.txt"; fi
n=$(printf '%s' "$(field KEYWORDS)" | wc -c | tr -d ' '); [ "$n" -le 100 ] || fail "KEYWORDS bytes ($n, at most 100)" "$EN/fields.txt"
if [ -f "$NOTES" ]; then n=$(wc -c < "$NOTES" | tr -d ' '); [ "$n" -le 4000 ] || fail "review-notes.txt bytes ($n, at most 4000)" "$EN/review-notes.txt"; fi

KW="$(field KEYWORDS)"
for w in $(field NAME) Tailscale Apple; do
  if printf '%s\n' "$KW" | grep -qiwF -- "$w"; then fail "KEYWORDS names an app or company ($w)" "$EN/fields.txt"; fi
done
for k in SUPPORT_URL MARKETING_URL PRIVACY_URL; do
  u="$(field $k)"
  [ -z "$u" ] || case "$u" in https://portty.app|https://portty.app/*) ;; *) fail "URL not on https://portty.app ($k)" "$EN/fields.txt" ;; esac
done

FILES=()
for d in "$EN" AppStore/review; do
  [ -d "$ROOT/$d" ] && while IFS= read -r f; do FILES+=("$f"); done < <(cd "$ROOT" && find "$d" -type f | sort)
done
# hits <label> <grep args...>: one violation per matching file:line; the matched text is never printed.
hits() {
  local label=$1 h
  shift
  h=$(cd "$ROOT" && grep -nH "$@" "${FILES[@]}" 2>/dev/null || true)
  [ -z "$h" ] || while IFS= read -r l; do fail "$label" "$(cut -d: -f1,2 <<< "$l")"; done <<< "$h"
}
if [ ${#FILES[@]} -gt 0 ]; then
  for f in "${FILES[@]}"; do
    iconv -f UTF-8 -t UTF-8 "$ROOT/$f" > /dev/null 2>&1 || { fail "invalid UTF-8" "$f"; continue; }
    bad=$(perl -CSD -ne 'print "$.\n" if /[^\x{0}-\x{FFFF}]|\p{M}/' "$ROOT/$f")
    [ -z "$bad" ] || fail "character outside the BMP or combining mark" "$f:$(echo $bad | tr ' ' ',')"
  done
  BL=$([ -f "$BANNED" ] && grep -v '^#' "$BANNED" | grep -v '^[[:space:]]*$' || true)
  if [ -n "$BL" ]; then hits "third-party product name" -iwF -f <(printf '%s\n' "$BL"); fi
  # [.] keeps this file free of anything shaped like a MagicDNS name.
  hits "MagicDNS name" -iE '[A-Za-z0-9-][.]ts[.]net'
  hits "tailnet IP" -E '(^|[^0-9.])100[.][0-9]{1,3}[.][0-9]{1,3}[.][0-9]{1,3}([^0-9]|$)'
  hits "email address" -E '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+([.][A-Za-z0-9-]+)*[.][A-Za-z]{2,}'
  hits "/Users/ path" -F '/Users/'
  if [ "$MODE" = final ]; then hits "unfilled pending token" -E '[A-Z][A-Z_]*_PENDING'; fi
fi

for f in "$FIELDS" "$DESC"; do
  [ -f "$f" ] || continue
  h=$(grep -niw Duo "$f" | grep -iwE 'tested|verified|certified' || true)
  [ -z "$h" ] || while IFS= read -r l; do fail "Duo hardware-testing claim" "${f#"$ROOT"/}:${l%%:*}"; done <<< "$h"
done

if [ -f "$NOTES" ]; then
  for p in Tailscale Portty portty.app "Try Demo Mode" "Simulator only"; do
    grep -qF "$p" "$NOTES" || fail "review notes missing \"$p\"" "$EN/review-notes.txt"
  done
  h=$(grep -niE '^[[:space:]]*(username|password|account)' "$NOTES" || true)
  [ -z "$h" ] || while IFS= read -r l; do fail "account line in review notes" "$EN/review-notes.txt:${l%%:*}"; done <<< "$h"
fi

[ "$FAIL" -eq 0 ] || exit 1
echo "METADATA OK"
