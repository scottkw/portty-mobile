#!/usr/bin/env bash
# Review readiness gate (STORE-04). Checks every item, prints "NOT READY: <item>" for each missing one and exits 1,
# prints "REVIEW READY (beta)" or "REVIEW READY (submit)" otherwise. Prints no host, IP, email or token.
#   beta   - build/testflight-AppStore/uploaded-build-number equals the build in the release log's last
#            "Review candidate" row; build/testflight-AppStore/audit.log ends in "RELEASE BUILD OK";
#            scripts/check-metadata.sh passes and review-notes.txt has no *_PENDING token; the live
#            https://portty.app/privacy and /support pages serve their <h1>; the release checklist's RC1 and RC2 rows
#            record a pass on iPhone and iPad
#   submit - beta, plus: a "Verdict: SIGNED OFF (release candidate build <n>" line (anchored, so "NOT SIGNED OFF"
#            never passes); a "Beta App Review | approved" (or "| waived", the user's logged decision) release-log row naming <n>; check-metadata.sh --final;
#            each App Store Connect entry step's final row (exact step-cell prefix, so per-step rows don't count);
#            AppStore/screenshots/MANIFEST.txt has all four classes and every image reviewed
# Usage: scripts/check-review-ready.sh beta|submit
set -euo pipefail

LEVEL=${1:-}
[ $# -eq 1 ] && { [ "$LEVEL" = beta ] || [ "$LEVEL" = submit ]; } || { echo "usage: $0 beta|submit" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PHASE="$ROOT/.planning/phases/07-app-store-release"
LOG="$PHASE/07-RELEASE-LOG.md"
CHECKLIST="$PHASE/07-RELEASE-CHECKLIST.md"
TF="$ROOT/build/testflight-AppStore"
NOTES="$ROOT/AppStore/metadata/en-US/review-notes.txt"
MANIFEST="$ROOT/AppStore/screenshots/MANIFEST.txt"
PENDING='[A-Z][A-Z_]*_PENDING'

FAIL=0
missing() { echo "NOT READY: $1"; FAIL=1; }
has() { [ -f "$2" ] && grep -qE "$1" "$2"; } # has <ERE> <file>

# --- beta ---
CANDIDATE=""
[ -f "$LOG" ] && CANDIDATE=$(grep -E '^\|[^|]*\| Review candidate \|' "$LOG" | tail -1 | grep -oE 'build [0-9]+' | head -1 | cut -d' ' -f2 || true)
UPLOADED=""
[ -f "$TF/uploaded-build-number" ] && UPLOADED=$(tr -d '[:space:]' < "$TF/uploaded-build-number")
if [ -z "$CANDIDATE" ]; then
  missing "release log has no Review candidate row with a build number"
elif [ -z "$UPLOADED" ]; then
  missing "build/testflight-AppStore/uploaded-build-number is missing or empty"
elif [ "$UPLOADED" != "$CANDIDATE" ]; then
  missing "uploaded AppStore build $UPLOADED is not the Review candidate build $CANDIDATE"
fi

[ -f "$TF/audit.log" ] && [ "$(grep -v '^[[:space:]]*$' "$TF/audit.log" | tail -1)" = "RELEASE BUILD OK" ] ||
  missing "build/testflight-AppStore/audit.log does not end in RELEASE BUILD OK"

if ! OUT=$("$ROOT/scripts/check-metadata.sh" 2>&1); then
  missing "scripts/check-metadata.sh fails"
  printf '%s\n' "$OUT" | grep 'METADATA VIOLATION' | sed 's/^/    /' || true
fi
[ -f "$NOTES" ] || missing "AppStore/metadata/en-US/review-notes.txt is missing"
has "$PENDING" "$NOTES" && missing "review-notes.txt has a pending token"

page() { # page <path> <heading>
  local html
  if ! html=$(curl -fsS --max-time 20 "https://portty.app/$1" 2>/dev/null); then
    missing "https://portty.app/$1 does not load"
  elif ! printf '%s' "$html" | grep -qE "<h1[^>]*>[[:space:]]*$2[[:space:]]*</h1>"; then
    missing "https://portty.app/$1 has no \"$2\" heading"
  fi
}
page privacy "Portty Mobile Privacy Policy"
page support "Portty Mobile Support"

# A row passes when some cell starts with "pass" and names both iPhone and iPad.
rc_pass() { # rc_pass <RC1|RC2>
  [ -f "$CHECKLIST" ] && awk -F'|' -v id="P7 $1" '
    { c = $3; gsub(/^ +| +$/, "", c) } c != id { next }
    { for (i = 4; i <= NF; i++) { c = $i; gsub(/^ +/, "", c); if (c ~ /^pass/ && c ~ /iPhone/ && c ~ /iPad/) ok = 1 } }
    END { exit ok ? 0 : 1 }' "$CHECKLIST"
}
rc_pass RC1 || missing "release checklist does not record RC1 passing on iPhone and iPad"
rc_pass RC2 || missing "release checklist does not record RC2 passing on iPhone and iPad"

# --- submit ---
if [ "$LEVEL" = submit ]; then
  N=${CANDIDATE:-none}
  has "^Verdict: SIGNED OFF \(release candidate build $N([^0-9]|$)" "$CHECKLIST" ||
    missing "release checklist has no \"Verdict: SIGNED OFF (release candidate build $N\" line"
  [ -f "$LOG" ] && grep -E '\| Beta App Review \| (approved|waived)' "$LOG" | grep -qE "(^|[^0-9])$N([^0-9]|$)" ||
    missing "release log has no \"Beta App Review | approved\" (or waived) row for build $N"
  if ! OUT=$("$ROOT/scripts/check-metadata.sh" --final 2>&1); then
    missing "scripts/check-metadata.sh --final fails"
    printf '%s\n' "$OUT" | grep 'METADATA VIOLATION' | sed 's/^/    /' || true
  fi
  for step in "DSA status |" "App Information | entered" "Pricing and availability | entered" \
    "App Privacy | entered" "Screenshots | uploaded" "Version page | saved"; do
    [ -f "$LOG" ] && grep -qF "| $step" "$LOG" || missing "release log has no \"$step\" row"
  done
  if [ -f "$MANIFEST" ]; then
    for class in iphone-6.1 ipad-13 duo-outer duo-inner; do
      awk -F' [|] ' -v c="$class" '!/^#/ && $2 == c { f = 1 } END { exit f ? 0 : 1 }' "$MANIFEST" ||
        missing "screenshot manifest lists no $class image"
    done
    UNREVIEWED=$(awk -F' [|] ' '!/^#/ && NF > 1 && $NF !~ /^reviewed/ { print $1 }' "$MANIFEST")
    [ -z "$UNREVIEWED" ] || missing "screenshot manifest has images awaiting review: $(echo $UNREVIEWED)"
  else
    missing "AppStore/screenshots/MANIFEST.txt is missing"
  fi
fi

[ "$FAIL" -eq 0 ] || exit 1
echo "REVIEW READY ($LEVEL)"
