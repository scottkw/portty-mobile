#!/usr/bin/env bash
# Local signed archive + export (+ altool validate, + upload) for internal TestFlight and the App Review candidate.
# Usage: [CONFIGURATION=Release|AppStore] [GUEST_LINKS=on|off] scripts/local-testflight.sh export|validate|upload
#   validate = export + altool --validate-app, no upload.
#   export and validate write to <folder>-export / <folder>-validate, so they never touch the uploaded build's folder.
# CONFIGURATION defaults to Release (build/testflight). AppStore (build/testflight-AppStore) is the App Review build:
# always guest links off, and the exported IPA is audited by scripts/check-release-build.sh before any altool call.
# GUEST_LINKS defaults to off, so a build made with no flag argument is review-safe (no guest code, no share
# extension). Internal TestFlight builds pass GUEST_LINKS=on explicitly (CONTEXT D-20); the first App Store review
# build is the default flag-off build unless the user decides otherwise in Phase 7 (CONTEXT O-1).
# Signing material: $PORTTY_SIGNING_DIR (default ~/portty-signing) and the login keychain. The share profile
# (Portty_Share_App_Store.mobileprovision, made by scripts/asc-share-profile.swift) is needed only when on.
# Never prints the Issuer ID, key contents or profile contents; no shell tracing.
set -euo pipefail

MODE="${1:-}"
case "$MODE" in export | validate | upload) ;; *)
  echo "usage: [CONFIGURATION=Release|AppStore] [GUEST_LINKS=on|off] $0 export|validate|upload" >&2
  exit 2
  ;;
esac

GUEST_LINKS="${GUEST_LINKS:-off}"
case "$GUEST_LINKS" in
on) GUEST_ARGS=() ;;
# The share target is still compiled when off (it is a target dependency) but never embedded, so it is left unsigned.
off) GUEST_ARGS=(GUEST_LINKS_CONDITION= GUEST_LINKS_EXCLUDE=PorttyShare.appex GUEST_SHARE_SIGNING=NO) ;;
*)
  echo "GUEST_LINKS must be on or off" >&2
  exit 2
  ;;
esac

# AppStore sets the flag-off build settings itself (no share extension), so guest links on would conflict with it.
CONFIGURATION="${CONFIGURATION:-Release}"
case "$CONFIGURATION" in
Release) OUT=build/testflight DERIVED=build/dd ;;
AppStore)
  OUT=build/testflight-AppStore DERIVED=build/dd-appstore-archive
  [ "$GUEST_LINKS" = off ] || { echo "CONFIGURATION=AppStore builds with guest links off; it conflicts with GUEST_LINKS=on" >&2; exit 2; }
  ;;
*)
  echo "CONFIGURATION must be Release or AppStore" >&2
  exit 2
  ;;
esac

cd "$(git rev-parse --show-toplevel)"
SIGNING_DIR="${PORTTY_SIGNING_DIR:-$HOME/portty-signing}"
TEAM="S2K7P43927"

# (2) Profile checks and install (mirrors scripts/ci-install-signing.sh, no temporary keychain).
# Each entry: file|Name|application-identifier.
PROFILES=("Portty_App_Store.mobileprovision|Portty App Store|$TEAM.app.portty.mobile")
if [ "$GUEST_LINKS" = on ]; then
  PROFILES+=("Portty_Share_App_Store.mobileprovision|Portty Share App Store|$TEAM.app.portty.mobile.share")
fi
for entry in "${PROFILES[@]}"; do
  IFS='|' read -r FILE WANT_NAME WANT_APPID <<<"$entry"
  PROFILE="$SIGNING_DIR/$FILE"
  [ -f "$PROFILE" ] || { echo "Missing $PROFILE" >&2; exit 1; }
  PROFILE_PLIST="$(security cms -D -i "$PROFILE")"
  NAME="$(plutil -extract Name raw - <<<"$PROFILE_PLIST")"
  APPID="$(plutil -extract Entitlements.application-identifier raw - <<<"$PROFILE_PLIST")"
  UUID="$(plutil -extract UUID raw - <<<"$PROFILE_PLIST")"
  if [ "$NAME" != "$WANT_NAME" ] || [ "$APPID" != "$WANT_APPID" ]; then
    echo "$FILE is '$NAME' / '$APPID'; expected '$WANT_NAME' / '$WANT_APPID'" >&2
    exit 1
  fi
  # Both bundles name explicit groups under the team prefix (the app's and the shared guest-link group).
  plutil -extract Entitlements.keychain-access-groups json -o - - <<<"$PROFILE_PLIST" | grep -qF "\"$TEAM.*\"" || {
    echo "$FILE does not allow the team's keychain groups" >&2
    exit 1
  }
  # Xcode 27 reads the first directory; older tooling reads the second.
  for d in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
    mkdir -p "$d"
    cp "$PROFILE" "$d/$UUID.mobileprovision"
  done
  echo "Installed profile: Name='$NAME' UUID=$UUID"
done

# (3) Distribution identity must already be in the login keychain.
# PORTTY_SIGNING_IDENTITY, else the one valid Apple Distribution identity of the profile's team. The name is never echoed.
IDENTITIES="$(security find-identity -v -p codesigning)"
IDENTITY="${PORTTY_SIGNING_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  MATCHES="$(grep -F 'Apple Distribution' <<<"$IDENTITIES" | grep -F "($TEAM)" || true)"
  [ -n "$MATCHES" ] && [ "$(wc -l <<<"$MATCHES")" -eq 1 ] || {
    echo "Expected exactly one valid Apple Distribution identity for team $TEAM in the keychain (or set PORTTY_SIGNING_IDENTITY)" >&2
    exit 1
  }
  IDENTITY="$(sed -E 's/^[^"]*"([^"]*)".*/\1/' <<<"$MATCHES")"
fi
grep -qF "$IDENTITY" <<<"$IDENTITIES" || { echo "The signing identity is not a valid identity in the keychain" >&2; exit 1; }

# (4) UTC epoch minutes: rises every run, independent of GitHub run numbers.
BUILD_NUMBER="${BUILD_NUMBER:-$(($(date -u +%s) / 60))}"
case "$BUILD_NUMBER" in '' | *[!0-9]*)
  echo "BUILD_NUMBER must be all digits" >&2
  exit 1
  ;;
esac

# (5) Signed archive and export; signing comes from the Release configuration (Pitfall 7).
echo "Configuration: $CONFIGURATION"
echo "Guest links: $GUEST_LINKS"
# Only an upload replaces $OUT: it holds the uploaded build's uploaded-build-number and audit.log, which check-review-ready.sh reads.
[ "$MODE" = upload ] || OUT="$OUT-$MODE"
rm -rf "$OUT"
mkdir -p "$OUT"
xcodebuild archive -project Portty.xcodeproj -scheme Portty -configuration "$CONFIGURATION" \
  -destination 'generic/platform=iOS' -archivePath "$OUT/Portty.xcarchive" \
  -derivedDataPath "$DERIVED" \
  -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" ${GUEST_ARGS[@]+"${GUEST_ARGS[@]}"}
xcodebuild -exportArchive -archivePath "$OUT/Portty.xcarchive" \
  -exportPath "$OUT/export" -exportOptionsPlist ExportOptions.plist

# (6) Exactly one IPA, and its CFBundleVersion must be the build number.
shopt -s nullglob
IPAS=("$OUT"/export/*.ipa)
shopt -u nullglob
[ "${#IPAS[@]}" -eq 1 ] || { echo "Expected exactly one IPA, found ${#IPAS[@]}" >&2; exit 1; }
IPA="${IPAS[0]}"
# Info.plist is binary: pipe it, a shell variable would drop its NUL bytes.
ipa_plist() { unzip -p "$IPA" "$2" | plutil -extract "$1" raw -; }
APP_PLIST='Payload/Portty.app/Info.plist'
SHARE_PLIST='Payload/Portty.app/PlugIns/PorttyShare.appex/Info.plist'
IPA_BUILD="$(ipa_plist CFBundleVersion "$APP_PLIST")"
# A captured listing: grep -q on a live unzip pipe can SIGPIPE it, and pipefail would flip the result.
LISTING="$(unzip -l "$IPA")"
[ "$IPA_BUILD" = "$BUILD_NUMBER" ] || { echo "IPA CFBundleVersion $IPA_BUILD != $BUILD_NUMBER" >&2; exit 1; }

# (7) The share extension: present, same versions, shared keychain group when on; no extension at all when off.
if [ "$GUEST_LINKS" = on ]; then
  grep -qF "$SHARE_PLIST" <<<"$LISTING" || { echo "IPA has no PorttyShare.appex" >&2; exit 1; }
  for key in CFBundleVersion CFBundleShortVersionString; do
    [ "$(ipa_plist "$key" "$SHARE_PLIST")" = "$(ipa_plist "$key" "$APP_PLIST")" ] ||
      { echo "PorttyShare $key differs from the app's" >&2; exit 1; }
  done
  UNZIPPED="$(mktemp -d)"
  trap 'rm -rf "$UNZIPPED"' EXIT
  unzip -q "$IPA" 'Payload/Portty.app/PlugIns/PorttyShare.appex/*' -d "$UNZIPPED"
  codesign -d --entitlements - --xml "$UNZIPPED/Payload/Portty.app/PlugIns/PorttyShare.appex" 2>/dev/null |
    plutil -extract keychain-access-groups json -o - - | grep -F "\"$TEAM.app.portty.mobile.shared\"" >/dev/null ||
    { echo "PorttyShare is not signed with the shared keychain group" >&2; exit 1; }
  echo "PorttyShare.appex: embedded, versions match, shared keychain group signed"
else
  ! grep -qE 'Payload/Portty\.app/PlugIns/.*\.appex/' <<<"$LISTING" || { echo "Flag-off IPA contains an app extension" >&2; exit 1; }
  echo "No app extension in the IPA"
fi
echo "Build $BUILD_NUMBER, version $(ipa_plist CFBundleShortVersionString "$APP_PLIST"), commit $(git rev-parse --short HEAD)"

# The review build is audited before the export-mode exit and every altool call; pipefail keeps the audit's status.
if [ "$CONFIGURATION" = AppStore ]; then
  EXPECT_BUILD="$BUILD_NUMBER" EXPECT_GUEST_LINKS=off scripts/check-release-build.sh "$IPA" 2>&1 | tee "$OUT/audit.log"
fi

[ "$MODE" = export ] && exit 0

# (8) Validate (and upload) with the App Store Connect API key.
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
[ "$MODE" = validate ] && { echo "Validated build $BUILD_NUMBER (not uploaded)"; exit 0; }
xcrun altool --upload-package "$IPA" --api-key "$KEY_ID" --api-issuer "$ISSUER" --p8-file-path "$P8"
printf '%s' "$BUILD_NUMBER" >"$OUT/uploaded-build-number"
echo "Uploaded build $BUILD_NUMBER"
