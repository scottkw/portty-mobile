#!/usr/bin/env bash
# Local signed Release archive + export (+ altool validate and upload) for internal TestFlight.
# Usage: scripts/local-testflight.sh export|upload
# Signing material: $PORTTY_SIGNING_DIR (default ~/portty-signing) and the login keychain.
# Never prints the Issuer ID or key contents; no shell tracing.
set -euo pipefail

MODE="${1:-}"
case "$MODE" in export | upload) ;; *)
  echo "usage: $0 export|upload" >&2
  exit 2
  ;;
esac

cd "$(git rev-parse --show-toplevel)"
SIGNING_DIR="${PORTTY_SIGNING_DIR:-$HOME/portty-signing}"
PROFILE="$SIGNING_DIR/Portty_App_Store.mobileprovision"
IDENTITY="Apple Distribution: <name> (S2K7P43927)"

# (2) Profile check and install (mirrors scripts/ci-install-signing.sh, no temporary keychain).
[ -f "$PROFILE" ] || { echo "Missing $PROFILE" >&2; exit 1; }
PROFILE_PLIST="$(security cms -D -i "$PROFILE")"
NAME="$(plutil -extract Name raw - <<<"$PROFILE_PLIST")"
APPID="$(plutil -extract Entitlements.application-identifier raw - <<<"$PROFILE_PLIST")"
UUID="$(plutil -extract UUID raw - <<<"$PROFILE_PLIST")"
if [ "$NAME" != "Portty App Store" ] || [ "$APPID" != "S2K7P43927.app.portty.mobile" ]; then
  echo "Profile is '$NAME' / '$APPID'; expected 'Portty App Store' / 'S2K7P43927.app.portty.mobile'" >&2
  exit 1
fi
# Xcode 27 reads the first directory; older tooling reads the second.
for d in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
  mkdir -p "$d"
  cp "$PROFILE" "$d/$UUID.mobileprovision"
done
echo "Installed profile: Name='$NAME' UUID=$UUID"

# (3) Distribution identity must already be in the login keychain.
security find-identity -v -p codesigning | grep -qF "$IDENTITY" || {
  echo "No valid '$IDENTITY' identity in the keychain" >&2
  exit 1
}

# (4) UTC epoch minutes: rises every run, independent of GitHub run numbers.
BUILD_NUMBER="${BUILD_NUMBER:-$(($(date -u +%s) / 60))}"
case "$BUILD_NUMBER" in '' | *[!0-9]*)
  echo "BUILD_NUMBER must be all digits" >&2
  exit 1
  ;;
esac

# (5) Signed archive and export; signing comes from the Release configuration (Pitfall 7).
rm -rf build/testflight
mkdir -p build/testflight
xcodebuild archive -project Portty.xcodeproj -scheme Portty -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/testflight/Portty.xcarchive \
  -derivedDataPath build/dd \
  -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
xcodebuild -exportArchive -archivePath build/testflight/Portty.xcarchive \
  -exportPath build/testflight/export -exportOptionsPlist ExportOptions.plist

# (6) Exactly one IPA, and its CFBundleVersion must be the build number.
shopt -s nullglob
IPAS=(build/testflight/export/*.ipa)
shopt -u nullglob
[ "${#IPAS[@]}" -eq 1 ] || { echo "Expected exactly one IPA, found ${#IPAS[@]}" >&2; exit 1; }
IPA="${IPAS[0]}"
# Info.plist is binary: pipe it, a shell variable would drop its NUL bytes.
ipa_plist() { unzip -p "$IPA" 'Payload/*.app/Info.plist' | plutil -extract "$1" raw -; }
IPA_BUILD="$(ipa_plist CFBundleVersion)"
[ "$IPA_BUILD" = "$BUILD_NUMBER" ] || { echo "IPA CFBundleVersion $IPA_BUILD != $BUILD_NUMBER" >&2; exit 1; }
echo "Build $BUILD_NUMBER, version $(ipa_plist CFBundleShortVersionString), commit $(git rev-parse --short HEAD)"

[ "$MODE" = export ] && exit 0

# (7) Validate and upload with the App Store Connect API key.
shopt -s nullglob
KEYS=("$SIGNING_DIR"/AuthKey_*.p8)
shopt -u nullglob
[ "${#KEYS[@]}" -eq 1 ] || { echo "Expected exactly one AuthKey_*.p8 in $SIGNING_DIR" >&2; exit 1; }
P8="${KEYS[0]}"
KEY_ID="$(basename "$P8" .p8)"
KEY_ID="${KEY_ID#AuthKey_}"
ISSUER="$(tr -d '[:space:]' <"$SIGNING_DIR/asc_issuer_id")"
[ -n "$ISSUER" ] || { echo "asc_issuer_id is empty" >&2; exit 1; }

xcrun altool --validate-app "$IPA" --api-key "$KEY_ID" --api-issuer "$ISSUER" --p8-file-path "$P8"
xcrun altool --upload-package "$IPA" --api-key "$KEY_ID" --api-issuer "$ISSUER" --p8-file-path "$P8"
printf '%s' "$BUILD_NUMBER" >build/testflight/uploaded-build-number
echo "Uploaded build $BUILD_NUMBER"
