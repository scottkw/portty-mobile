#!/usr/bin/env bash
# CI only (testflight job): temporary keychain, Apple Distribution p12, App Store provisioning profile.
# Reads DIST_CERT_P12_BASE64, DIST_CERT_PASSWORD, PROVISIONING_PROFILE_BASE64 from the environment.
set -euo pipefail

EXPECTED_PROFILE_NAME="Portty App Store"
KC="$RUNNER_TEMP/ci.keychain-db"
KP="$(uuidgen)"

security create-keychain -p "$KP" "$KC"
security set-keychain-settings -lut 21600 "$KC"
security unlock-keychain -p "$KP" "$KC"

printf '%s' "$DIST_CERT_P12_BASE64" | base64 --decode > "$RUNNER_TEMP/dist.p12"
security import "$RUNNER_TEMP/dist.p12" -k "$KC" -P "$DIST_CERT_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security
security set-key-partition-list -S apple-tool:,apple: -s -k "$KP" "$KC" > /dev/null
security list-keychains -d user -s "$KC" login.keychain-db

printf '%s' "$PROVISIONING_PROFILE_BASE64" | base64 --decode > "$RUNNER_TEMP/p.mobileprovision"
PROFILE_PLIST="$(security cms -D -i "$RUNNER_TEMP/p.mobileprovision")"
UUID="$(plutil -extract UUID raw - <<< "$PROFILE_PLIST")"
NAME="$(plutil -extract Name raw - <<< "$PROFILE_PLIST")"

# Xcode 27 reads the first directory; older tooling reads the second.
for d in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
  mkdir -p "$d"
  cp "$RUNNER_TEMP/p.mobileprovision" "$d/$UUID.mobileprovision"
done

echo "Installed profile: Name='$NAME' UUID=$UUID"
if [ "$NAME" != "$EXPECTED_PROFILE_NAME" ]; then
  echo "Profile Name '$NAME' != '$EXPECTED_PROFILE_NAME' (PROVISIONING_PROFILE_SPECIFIER)" >&2
  exit 1
fi
