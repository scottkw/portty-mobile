#!/usr/bin/env bash
# Release build audit (STORE-04, CONTEXT D-03). Reads a built artifact, changes nothing, and fails naming the check on:
#   diagnostics     a Diagnostics type, the diagnostics-autorun flag or a -uitest- launch argument in the binary (or a
#                   dylib beside it); needles come from the source tree at run time and each must match as a whole
#                   identifier, so a shipped string that merely contains a short type name never fails it
#   manifest        PrivacyInfo.xcprivacy missing at the app root, not valid, or NSPrivacyTracking not false
#   requiredreason  the binary imports a covered required-reason symbol (or names a covered API) whose category the
#                   manifest does not declare
#   remoteui        an https string outside the reviewed allowlist below, or an interim-page needle (/desktop/?cap=,
#                   loadRequest:, loadFileURL, desktop/check in PorttyViewer.html)
#   guestoff        guest links expected off (EXPECT_GUEST_LINKS, default off) but PlugIns exists or the binary holds a
#                   GUEST_STRINGS entry of scripts/check-guest-flag-off.sh; when on, an embedded .appex has no manifest
#   plist           ITSAppUsesNonExemptEncryption not false, CFBundleShortVersionString not EXPECT_VERSION (default
#                   1.0.0), CFBundleVersion not EXPECT_BUILD (when set), no UILaunchScreen, UIRequiresFullScreen true,
#                   NSAppTransportSecurity present, or MinimumOSVersion not 26.0
#   artifacts       signing material (*.p8, *.p12, *.cer, a *.mobileprovision other than embedded.mobileprovision), a
#                   .planning path, or a /Users/ string in the bundle
#   signed          (.ipa only) get-task-allow true, or a development profile (ProvisionedDevices, get-task-allow)
# Usage: scripts/check-release-build.sh <Portty.ipa | Portty.xcarchive | Portty.app>
#        scripts/check-release-build.sh --needles    (print the derived diagnostics needles, for the self-test)
# Exit 0 and "RELEASE BUILD OK" only after every check ran; exit 1 on a violation (RELEASE BUILD VIOLATION: <check>: ...
# on stderr); exit 2 on no argument or an unsupported path. Prints check names and matched needles, never file content.
set -euo pipefail

cd "$(dirname "$0")/.."

usage() {
  echo "usage: scripts/check-release-build.sh <Portty.ipa | Portty.xcarchive | Portty.app>" >&2
  exit 2
}
[ $# -eq 1 ] || usage
IN=${1%/}
EXPECT_VERSION=${EXPECT_VERSION:-1.0.0}
EXPECT_BUILD=${EXPECT_BUILD:-}
EXPECT_GUEST_LINKS=${EXPECT_GUEST_LINKS:-off}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Diagnostics needles: every top-level type declared under Portty/Diagnostics, the names of the known spike views, the
# autorun flag and every -uitest- launch argument written in the source (full name, so the bare prefix is never a needle).
# A Diagnostics type whose name a shipped file declares too (TerminalHost) cannot be told apart by name; it is dropped.
needles() {
  local decl='(struct|class|enum|actor)[[:space:]]+[A-Za-z_][A-Za-z0-9_]*'
  find Portty PorttyKit/Sources -name '*.swift' -not -path 'Portty/Diagnostics/*' -print0 | xargs -0 grep -hoE "\\b$decl" | awk '{print $NF}' | sort -u > "$WORK/shipped-types.txt"
  {
    grep -hoE "^((private|fileprivate|public|internal|final|@[A-Za-z]+)[[:space:]]+)*$decl" Portty/Diagnostics/*.swift | awk '{print $NF}' | sort -u | grep -vxFf "$WORK/shipped-types.txt" || true
    printf '%s\n' DiagnosticsView DiagnosticsModel TerminalSpikeView DesktopWebView diagnostics-autorun
    grep -rhoE '"-uitest-[a-z0-9-]+"' Portty | tr -d '"'
  } | sort -u
}
if [ "$IN" = --needles ]; then
  needles
  exit 0
fi

case "$IN" in
  *.ipa)
    [ -f "$IN" ] || usage
    unzip -q "$IN" -d "$WORK/ipa"
    APP=$WORK/ipa/Payload/Portty.app
    SIGNED=1
    ;;
  *.xcarchive)
    [ -d "$IN" ] || usage
    APP=$IN/Products/Applications/Portty.app
    SIGNED=0
    ;;
  *.app)
    [ -d "$IN" ] || usage
    APP=$IN
    SIGNED=0
    ;;
  *) usage ;;
esac
[ -f "$APP/Portty" ] || { echo "RELEASE BUILD VIOLATION: input: no Portty.app with a Portty binary in $IN" >&2; exit 1; }

FAIL=0
fail() { # fail <check> <detail>
  echo "RELEASE BUILD VIOLATION: $1: $2" >&2
  FAIL=1
}
plist() { # plist <file> <key>: the raw value, or empty when the key is absent
  plutil -extract "$2" raw -o - "$1" 2>/dev/null || true
}
has_key() { plutil -type "$2" "$1" > /dev/null 2>&1; }
count() { # count <fixed string> <file>: matching lines (grep -c reads to the end; exit 1 on none is fine)
  grep -cF -- "$1" "$2" || true
}

# The binary plus any dylib at the top of the app (a Debug build splits its code into Portty.debug.dylib).
BINS=("$APP/Portty")
for f in "$APP"/*.dylib; do [ -f "$f" ] && BINS+=("$f"); done

needles > "$WORK/needles.txt"
[ "$(wc -l < "$WORK/needles.txt")" -ge 10 ] || { echo "RELEASE BUILD VIOLATION: diagnostics: needle list came out near empty; the check would pass vacuously" >&2; exit 1; }

# The https strings the app may carry. Each is a prefix; every one is data or an external link, never a web view load
# (the viewer page is a bundled string, scripts/check-backend-boundary.sh checks (a)-(e)).
ALLOWED_HTTPS=(
  "https://api.tailscale.com"                    # LiveTailscaleDirectory.base: URLSession device list with the user's own credential
  "https://portty.app"                           # SetupChecklistView "Get Portty" link and the Settings Privacy Policy link, both opened in Safari
  "https://apps.apple.com/app/id1470499037"      # SetupChecklistView "Get Tailscale" App Store link, opened outside the app
  "https://viewer.portty.invalid/"               # ViewerWebView.baseURL: base URL for loadHTMLString of the bundled page; .invalid never resolves
  "https://demo.invalid:7444/sessions/demo"      # ScriptedMacBackend demo session url: data only
  "https://demo-studio.demo.invalid:"            # DemoMac sessions url prefix: data only, .invalid never resolves
)
# Required-reason categories (RESEARCH "Required-reason audit"): symbol or API name -> category.
FILETS=NSPrivacyAccessedAPICategoryFileTimestamp BOOTT=NSPrivacyAccessedAPICategorySystemBootTime
DISKSP=NSPrivacyAccessedAPICategoryDiskSpace KEYBD=NSPrivacyAccessedAPICategoryActiveKeyboards

check_urls() { # check_urls <file> <label>: every http(s) URL in <file> must start with an allowlist entry
  grep -oE "https?://[^[:space:]\"'<>)\\]*" "$1" | sort -u > "$WORK/urls.txt" || true
  while IFS= read -r url; do
    [ -n "$url" ] || continue
    ok=0
    for allowed in "${ALLOWED_HTTPS[@]}"; do
      case "$url" in "$allowed"*) ok=1 ;; esac
    done
    [ "$ok" -eq 1 ] || fail remoteui "$2 has a URL outside the allowlist: $url"
  done < "$WORK/urls.txt"
}

# --- diagnostics ---
for bin in "${BINS[@]}"; do
  strings -a "$bin" > "$WORK/strings.txt"
  # -w: a hit must not touch a letter, digit or underscore.
  for needle in $(grep -owFf "$WORK/needles.txt" "$WORK/strings.txt" | sort -u || true); do
    fail diagnostics "${bin#"$APP/"} contains $needle"
  done
done

# --- manifest ---
MANIFEST=$APP/PrivacyInfo.xcprivacy
if [ ! -f "$MANIFEST" ]; then
  fail manifest "PrivacyInfo.xcprivacy is missing from the app root"
elif ! plutil -lint "$MANIFEST" > /dev/null 2>&1; then
  fail manifest "PrivacyInfo.xcprivacy is not a valid property list"
elif [ "$(plist "$MANIFEST" NSPrivacyTracking)" != false ]; then
  fail manifest "NSPrivacyTracking is not false"
fi

# --- requiredreason, remoteui, guestoff (one strings pass per binary) ---
declared() { # declared <category>: 0 when the manifest lists it
  [ -f "$MANIFEST" ] && plutil -convert xml1 -o - "$MANIFEST" 2> /dev/null | grep -qF "<string>$1</string>"
}
need() { # need <category> <what used it> <binary>
  declared "$1" || fail requiredreason "${3#"$APP/"} uses $2 but the manifest declares no $1"
}
GUEST_LIST=$(sed -n '/^GUEST_STRINGS=(/,/^)/p' scripts/check-guest-flag-off.sh | grep -oE '"[^"]*"' | tr -d '"' || true)
[ -n "$GUEST_LIST" ] || { echo "RELEASE BUILD VIOLATION: guestoff: no GUEST_STRINGS read from scripts/check-guest-flag-off.sh; the check would pass vacuously" >&2; exit 1; }
for bin in "${BINS[@]}"; do
  strings -a "$bin" > "$WORK/strings.txt"
  nm -u "$bin" 2> /dev/null | sed 's/^ *//' > "$WORK/nm.txt" || true
  for sym in stat fstat fstatat lstat getattrlist getattrlistbulk fgetattrlist getattrlistat; do
    grep -qxF "_$sym" "$WORK/nm.txt" && need "$FILETS" "$sym" "$bin"
  done
  grep -qxF _mach_absolute_time "$WORK/nm.txt" && need "$BOOTT" mach_absolute_time "$bin"
  for sym in statfs statvfs fstatfs fstatvfs; do
    grep -qxF "_$sym" "$WORK/nm.txt" && need "$DISKSP" "$sym" "$bin"
  done
  [ "$(count systemUptime "$WORK/strings.txt")" -eq 0 ] || need "$BOOTT" systemUptime "$bin"
  [ "$(count activeInputModes "$WORK/strings.txt")" -eq 0 ] || need "$KEYBD" activeInputModes "$bin"
  [ "$(count volumeAvailableCapacity "$WORK/strings.txt")" -eq 0 ] || need "$DISKSP" volumeAvailableCapacity "$bin"
  for key in contentModificationDateKey creationDateKey; do
    [ "$(count "$key" "$WORK/strings.txt")" -eq 0 ] || need "$FILETS" "$key" "$bin"
  done

  # remoteui
  check_urls "$WORK/strings.txt" "${bin#"$APP/"}"
  for needle in '/desktop/?cap=' 'loadRequest:' loadFileURL; do
    [ "$(count "$needle" "$WORK/strings.txt")" -eq 0 ] || fail remoteui "${bin#"$APP/"} contains $needle"
  done

  # guestoff
  if [ "$EXPECT_GUEST_LINKS" = off ]; then
    while IFS= read -r s; do
      [ "$(count "$s" "$WORK/strings.txt")" -eq 0 ] || fail guestoff "${bin#"$APP/"} contains the guest string \"$s\""
    done <<< "$GUEST_LIST"
  fi
done
# The bundled viewer resources get the same URL rule and the interim-page rule.
for res in "$APP"/*.html "$APP"/*.js; do
  [ -f "$res" ] || continue
  check_urls "$res" "${res#"$APP/"}"
  [ "$(count 'desktop/check' "$res")" -eq 0 ] || fail remoteui "${res#"$APP/"} names desktop/check"
  [ "$(count '/desktop/?cap=' "$res")" -eq 0 ] || fail remoteui "${res#"$APP/"} contains /desktop/?cap="
done
if [ "$EXPECT_GUEST_LINKS" = off ]; then
  [ ! -e "$APP/PlugIns" ] || fail guestoff "PlugIns exists but guest links are expected off"
else
  while IFS= read -r ext; do
    [ -n "$ext" ] || continue
    plutil -lint "$ext/PrivacyInfo.xcprivacy" > /dev/null 2>&1 || fail guestoff "${ext#"$APP/"} has no valid PrivacyInfo.xcprivacy"
  done < <(find "$APP" -name '*.appex' -type d)
fi

# --- plist ---
INFO=$APP/Info.plist
[ "$(plist "$INFO" ITSAppUsesNonExemptEncryption)" = false ] || fail plist "ITSAppUsesNonExemptEncryption is not false"
[ "$(plist "$INFO" CFBundleShortVersionString)" = "$EXPECT_VERSION" ] || fail plist "CFBundleShortVersionString is not $EXPECT_VERSION"
[ -z "$EXPECT_BUILD" ] || [ "$(plist "$INFO" CFBundleVersion)" = "$EXPECT_BUILD" ] || fail plist "CFBundleVersion is not $EXPECT_BUILD"
has_key "$INFO" UILaunchScreen || fail plist "UILaunchScreen is missing"
[ "$(plist "$INFO" UIRequiresFullScreen)" != true ] || fail plist "UIRequiresFullScreen is true"
! has_key "$INFO" NSAppTransportSecurity || fail plist "NSAppTransportSecurity is present"
[ "$(plist "$INFO" MinimumOSVersion)" = 26.0 ] || fail plist "MinimumOSVersion is not 26.0"

# --- artifacts ---
while IFS= read -r f; do
  [ -n "$f" ] || continue
  fail artifacts "signing material or an extra profile in the bundle: ${f#"$APP/"}"
done < <(find "$APP" -type f \( -name '*.p8' -o -name '*.p12' -o -name '*.cer' -o \( -name '*.mobileprovision' ! -name embedded.mobileprovision \) \))
[ -z "$(find "$APP" -path '*/.planning*' -print -quit)" ] || fail artifacts "a .planning path is in the bundle"
for bin in "${BINS[@]}"; do
  strings -a "$bin" > "$WORK/strings.txt"
  [ "$(count /Users/ "$WORK/strings.txt")" -eq 0 ] || fail artifacts "${bin#"$APP/"} contains a /Users/ path"
done

# --- signed ---
if [ "$SIGNED" -eq 1 ]; then
  if codesign -d --entitlements :- "$APP" > "$WORK/ents.plist" 2> /dev/null && [ -s "$WORK/ents.plist" ]; then
    [ "$(plist "$WORK/ents.plist" get-task-allow)" != true ] || fail signed "get-task-allow is true"
  else
    fail signed "no readable entitlements; the IPA is not signed"
  fi
  if security cms -D -i "$APP/embedded.mobileprovision" > "$WORK/profile.plist" 2> /dev/null; then
    ! has_key "$WORK/profile.plist" ProvisionedDevices || fail signed "the profile lists ProvisionedDevices (a development or ad hoc profile)"
    [ "$(plist "$WORK/profile.plist" Entitlements.get-task-allow)" != true ] || fail signed "the profile allows get-task-allow"
  else
    fail signed "embedded.mobileprovision is missing or unreadable"
  fi
else
  echo "signed check skipped: not an .ipa"
fi

[ "$FAIL" -eq 0 ] || exit 1
echo "RELEASE BUILD OK"
