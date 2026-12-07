#!/usr/bin/env bash
# Duo gating gate (Phase 6 CONTEXT D-01, D-02, D-03, D-05). Exits 1 and lists file:line per violation, prints
# "DUO GATING OK" otherwise.
#   (1) iOS 27.1 Duo API names appear in Portty/ and PorttyKit/Sources only in the adapter and the DIAGNOSTICS probe
#   (2) Duo files never read the hinge angle
#   (3) Duo files never use the main screen, the idiom, the interface or device orientation or a model identifier
#   (4) Duo files never hard-code a Duo display dimension (tests may)
# Comments count as matches on purpose: the rule is about the whole file.
# Usage: scripts/check-duo-gating.sh [--root DIR | selfcheck]
#   selfcheck plants each Duo API name in a temp Portty/Foo.swift and fails unless the gate rejects every one.
set -euo pipefail

# The token lists, one ERE each.
DUO_API='\b(reservedRegions|onHingeChange|UIHinge[A-Za-z]*|toolbarVerticalEdge|toolbarVerticalBehavior|verticalBarEdge|ArrangementView|UIArrangementViewController|arrangementViewStyle|ReservedRegion|DeviceHinge)\b'
ANGLE='\.angle\b|[Hh]ingeAngle'
DEVICE='\bUIScreen\b|\buserInterfaceIdiom\b|\binterfaceOrientation\b|\bUIDevice\b|\butsname\b|\bsysctlbyname\b|hw\.machine|\bmodelIdentifier\b'
# The Duo inner and outer display sizes (RESEARCH geometry table: 951 x 669, 466 x 678).
SIZES='(^|[^0-9.])(951|669|466|678)([^0-9]|$)'
ALLOWED_API="Portty/Workspace/DuoPostureAdapter.swift|Portty/Diagnostics/DuoProbeView.swift"
# Globs, expanded under the root.
DUO_FILES='Portty/Workspace/Duo*.swift Portty/Workspace/LaptopMode.swift Portty/Terminal/LaptopTerminalLower.swift
  Portty/Desktop/LaptopDesktopLower.swift Portty/Diagnostics/DuoProbeView.swift PorttyKit/Sources/PorttyKit/Layout/*.swift'

if [ "${1:-}" = selfcheck ]; then
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  mkdir -p "$tmp/Portty"
  "$0" --root "$tmp" > /dev/null || { echo "selfcheck: an empty root failed" >&2; exit 1; }
  for name in reservedRegions onHingeChange UIHingeInteraction ReservedRegion DeviceHinge ArrangementView; do
    echo "let x = $name.self" > "$tmp/Portty/Foo.swift"
    ! "$0" --root "$tmp" 2> /dev/null > /dev/null || { echo "selfcheck: '$name' outside the adapter passed" >&2; exit 1; }
  done
  echo "DUO GATING SELFCHECK OK"
  exit 0
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ $# -ge 1 ]; then
  [ "$1" = --root ] && [ $# -eq 2 ] || { echo "usage: $0 [--root DIR]" >&2; exit 2; }
  ROOT="$(cd "$2" && pwd)"
fi
cd "$ROOT"

FAIL=0
# report <rule> <hits>
report() {
  [ -n "$2" ] || return 0
  echo "DUO GATING VIOLATION: $1" >&2
  printf '%s\n' "$2" >&2
  FAIL=1
}

DIRS=()
for d in Portty PorttyKit/Sources; do [ -d "$d" ] && DIRS+=("$d"); done
if [ ${#DIRS[@]} -gt 0 ]; then
  report "Duo API outside ${ALLOWED_API//|/ and }" \
    "$(grep -rnE --include='*.swift' "$DUO_API" "${DIRS[@]}" | grep -vE "^(${ALLOWED_API//./\\.}):" || true)"
fi

# Missing files (and unmatched globs) are skipped.
FILES=()
shopt -s nullglob
for f in $DUO_FILES; do [ -f "$f" ] && FILES+=("$f"); done
if [ ${#FILES[@]} -gt 0 ]; then
  report "hinge angle read in a Duo file" "$(grep -nHE "$ANGLE" "${FILES[@]}" || true)"
  report "main screen, idiom, orientation or model identifier in a Duo file" "$(grep -nHE "$DEVICE" "${FILES[@]}" || true)"
  report "hard-coded Duo display size in a Duo file" "$(grep -nHE "$SIZES" "${FILES[@]}" || true)"
fi

[ "$FAIL" -eq 0 ] || exit 1
echo "DUO GATING OK"
