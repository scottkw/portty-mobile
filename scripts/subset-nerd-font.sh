#!/usr/bin/env bash
# Builds Portty/Resources/Fonts/SymbolsNerdFontMono-Subset.ttf from the Nerd Fonts symbols-only release.
# Run once by hand on the developer Mac; the output is committed and CI never runs this.
#
# Why: the Font Logos glyph set (U+F300 to U+F385) has no licence we can ship, so it is removed.
# SIL OFL 1.1 forbids Reserved Font Names on modified versions, so the subset is renamed.
#
# Pinned inputs (human-approved in plan 02-07, Task 1):
#   fonttools 4.69.1, Nerd Fonts v3.5.1
# Recorded output (update by hand if the inputs change):
#   OUTPUT_SHA256=51a825680f382fc9f0b73a4fda80ecd8f522fd0fe94d3f4db0fc7fae5a141241
set -euo pipefail

NERD_FONTS_TAG="v3.5.1"
FONTTOOLS_VERSION="4.69.1"
ARCHIVE_SHA256="fdca3682534f6f65e1ccb2345b0362ccf67d9b8eca7c8025330946e93e2473bc"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENV="$ROOT/build/fontvenv"
WORK="$ROOT/build/font"
ARCHIVE="$WORK/NerdFontsSymbolsOnly.zip"
EXTRACT="$WORK/extract-$NERD_FONTS_TAG"
FULL="$EXTRACT/SymbolsNerdFontMono-Regular.ttf"
OUT="$ROOT/Portty/Resources/Fonts/SymbolsNerdFontMono-Subset.ttf"
LICENSE_OUT="$ROOT/Portty/Resources/Licenses/SymbolsNerdFontMono-LICENSE.txt"

mkdir -p "$WORK" "$(dirname "$OUT")" "$(dirname "$LICENSE_OUT")"

# 1. Project-local virtual environment with exactly the approved fonttools (never a global pip).
[ -x "$VENV/bin/python" ] || python3 -m venv "$VENV"
if [ "$("$VENV/bin/python" -I -c 'import fontTools; print(fontTools.version)' 2>/dev/null || true)" != "$FONTTOOLS_VERSION" ]; then
  "$VENV/bin/pip" install --disable-pip-version-check "fonttools==$FONTTOOLS_VERSION"
fi

# 2. Download the pinned archive and check its checksum.
if [ ! -f "$ARCHIVE" ]; then
  curl -fsSL -o "$ARCHIVE" \
    "https://github.com/ryanoasis/nerd-fonts/releases/download/$NERD_FONTS_TAG/NerdFontsSymbolsOnly.zip"
fi
ACTUAL_SHA256="$(shasum -a 256 "$ARCHIVE" | cut -d' ' -f1)"
if [ "$ACTUAL_SHA256" != "$ARCHIVE_SHA256" ]; then
  echo "FATAL: archive sha256 mismatch: expected $ARCHIVE_SHA256 got $ACTUAL_SHA256" >&2
  exit 1
fi

# 3. Extract into a fresh directory (the archive is untrusted data).
rm -rf "$EXTRACT"
mkdir -p "$EXTRACT"
unzip -q -j "$ARCHIVE" "SymbolsNerdFontMono-Regular.ttf" -d "$EXTRACT"
if unzip -l "$ARCHIVE" | grep -q ' LICENSE$'; then
  unzip -q -j "$ARCHIVE" "LICENSE" -d "$EXTRACT"
  cp "$EXTRACT/LICENSE" "$LICENSE_OUT"
else
  gh api -H 'Accept: application/vnd.github.raw' \
    "repos/ryanoasis/nerd-fonts/contents/LICENSE?ref=$NERD_FONTS_TAG" > "$LICENSE_OUT"
fi

# 4. Subset: every codepoint except the Font Logos range, keeping layout features, .notdef and all name records.
"$VENV/bin/pyftsubset" "$FULL" \
  --unicodes='U+0000-F2FF,U+F386-10FFFF' \
  --layout-features='*' \
  --notdef-glyph --notdef-outline \
  --name-IDs='*' --name-languages='*' \
  --glyph-names \
  --output-file="$EXTRACT/subset.ttf"

# 5. Rename the family (OFL Reserved Font Name), then assert the cmap. Any failure exits 1.
"$VENV/bin/python" -I - "$EXTRACT/subset.ttf" "$OUT" <<'PY'
import sys
from fontTools.ttLib import TTFont

src, dst = sys.argv[1], sys.argv[2]
FAMILY = "Portty Symbols Subset"
font = TTFont(src)

# name IDs 1 family, 3 unique id, 4 full name, 6 PostScript name, 16 typographic family
new = {1: FAMILY, 3: FAMILY + " Regular", 4: FAMILY + " Regular", 6: "PorttySymbolsSubset-Regular", 16: FAMILY}
for rec in font["name"].names:
    if rec.nameID in new:
        rec.string = new[rec.nameID]
font.save(dst)

cmap = TTFont(dst).getBestCmap()
logos = [hex(c) for c in cmap if 0xF300 <= c <= 0xF385]
required = {
    0xE0B0: "Powerline", 0xE5FA: "Seti", 0xE700: "Devicons", 0xEA60: "Codicons",
    0xF000: "Font Awesome", 0xE300: "Weather Icons", 0xE000: "Pomicons",
    0xF0001: "Material Design", 0xF408: "Octicons",
}
missing = [f"{hex(c)} {n}" for c, n in required.items() if c not in cmap]
if logos or missing:
    print(f"SUBSET FAILED logos={logos} missing={missing}", file=sys.stderr)
    sys.exit(1)
print(f"glyphs={len(cmap)}")
PY

OUTPUT_SHA256="$(shasum -a 256 "$OUT" | cut -d' ' -f1)"
GLYPHS="$("$VENV/bin/python" -I -c 'import sys; from fontTools.ttLib import TTFont; print(len(TTFont(sys.argv[1]).getBestCmap()))' "$OUT")"
echo "SUBSET OK $GLYPHS $OUTPUT_SHA256"
