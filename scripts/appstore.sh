#!/bin/bash
# Builds the Mac App Store version of Notchako.
#
# The App Store version differs from the GitHub version (scripts/bundle.sh):
#   - runs in Apple's App Sandbox (Support/AppStore/Notchako.entitlements)
#   - uses only public Apple APIs: music comes from Apple Music and Spotify
#     through Apple Events instead of the MediaRemote helper
#   - includes Apple's privacy manifest (Support/AppStore/PrivacyInfo.xcprivacy)
#   - is a universal app (Apple silicon + Intel)
#
# Test on this Mac (no Apple account needed):
#   scripts/appstore.sh
#   → build/AppStore/Notchako.app, sandboxed and signed just for this Mac
#
# Make the package to upload to App Store Connect:
#   TEAM_ID=ABCDE12345 \
#   APP_IDENTITY="3rd Party Mac Developer Application: Your Name (ABCDE12345)" \
#   INSTALLER_IDENTITY="3rd Party Mac Developer Installer: Your Name (ABCDE12345)" \
#   PROFILE=~/Downloads/Notchako_Mac_App_Store.provisionprofile \
#   scripts/appstore.sh
#   → build/AppStore/Notchako.pkg (upload it with Apple's Transporter app)
#
# ("Apple Distribution: …" also works for APP_IDENTITY, and
#  "Mac Installer Distribution: …" for INSTALLER_IDENTITY.)
#
# One-command release (build, sign, raise the build number, upload, and wait
# until Apple has processed it):
#   scripts/appstore.sh --upload
# Put your details once in ~/.appstoreconnect/notchako.env (outside the repo,
# so they are never committed):
#   TEAM_ID=ABCDE12345
#   APP_IDENTITY="Apple Distribution: Your Name (ABCDE12345)"
#   INSTALLER_IDENTITY="3rd Party Mac Developer Installer: Your Name (ABCDE12345)"
#   PROFILE="$HOME/.appstoreconnect/Notchako_Mac_App_Store.provisionprofile"
#   API_KEY=XXXXXXXXXX          # App Store Connect API key ID
#   API_ISSUER=xxxxxxxx-xxxx-…  # App Store Connect issuer ID
# and the key file at ~/.appstoreconnect/private_keys/AuthKey_<API_KEY>.p8
set -euo pipefail
cd "$(dirname "$0")/.."

UPLOAD=0
[[ "${1:-}" == "--upload" ]] && UPLOAD=1
CONFIG="$HOME/.appstoreconnect/notchako.env"
# shellcheck disable=SC1090
[[ -f "$CONFIG" ]] && source "$CONFIG"

if (( UPLOAD )); then
  : "${APP_IDENTITY:?Set APP_IDENTITY in $CONFIG}"
  : "${API_KEY:?Set API_KEY in $CONFIG (App Store Connect → Users and Access → Integrations)}"
  : "${API_ISSUER:?Set API_ISSUER in $CONFIG}"
  # Every upload needs a higher build number than the last one.
  # Individual keys (Users and Access → Integrations → Individual Keys) sign in as you.
  AUTH=(--api-key "$API_KEY" --api-issuer "$API_ISSUER")
  [[ "${API_KEY_SUBJECT:-}" == "user" ]] && AUTH+=(--api-key-subject user)
  NEXT=$(( $(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Support/Info.plist) + 1 ))
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $NEXT" Support/Info.plist
  echo "Build number raised to $NEXT (commit Support/Info.plist afterwards)."
fi

SCRATCH="$HOME/Library/Caches/Notchako-appstore-build"
# Assembled and signed outside iCloud-synced folders (iCloud adds hidden
# Finder tags that break the signature), then copied to build/AppStore.
STAGE="$SCRATCH/stage"
OUT=build/AppStore
APP="$STAGE/Notchako.app"
ENTITLEMENTS=Support/AppStore/Notchako.entitlements
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Support/Info.plist)
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Support/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Support/Info.plist)

echo "Building Notchako $VERSION ($BUILD) for the Mac App Store…"
FLAGS=(-c release --arch arm64 --arch x86_64 -Xswiftc -DAPPSTORE --scratch-path "$SCRATCH")
NOTCHAKO_EDITION=appstore swift build "${FLAGS[@]}"
BIN="$(NOTCHAKO_EDITION=appstore swift build "${FLAGS[@]}" --show-bin-path)/Notchako"

rm -rf "$STAGE" "$OUT"
mkdir -p "$OUT" "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Notchako"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Support/AppStore/PrivacyInfo.xcprivacy "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
printf "APPL????" > "$APP/Contents/PkgInfo"

xattr -cr "$APP"

if [[ -n "${APP_IDENTITY:-}" ]]; then
  : "${TEAM_ID:?Set TEAM_ID (your 10-character Apple team ID)}"
  : "${PROFILE:?Set PROFILE (the Mac App Store provisioning profile you downloaded)}"
  : "${INSTALLER_IDENTITY:?Set INSTALLER_IDENTITY (your Mac installer certificate name)}"
  # -X skips extended attributes: a downloaded profile carries a quarantine
  # flag, and Apple rejects any file in the app that has one (ITMS-91109).
  cp -X "$PROFILE" "$APP/Contents/embedded.provisionprofile"
  # The App Store also needs the app and team IDs inside the signature.
  SIGNED="$STAGE/signing.entitlements"
  cp "$ENTITLEMENTS" "$SIGNED"
  /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $TEAM_ID.$BUNDLE_ID" \
                          -c "Add :com.apple.developer.team-identifier string $TEAM_ID" "$SIGNED"
  xattr -cr "$APP"
  codesign --force --options runtime --timestamp --entitlements "$SIGNED" --sign "$APP_IDENTITY" "$APP"
  rm "$SIGNED"
  codesign --verify --deep --strict --verbose=2 "$APP"
  productbuild --component "$APP" /Applications --sign "$INSTALLER_IDENTITY" "$STAGE/Notchako.pkg"
  # Double-check the package before it goes anywhere near Apple.
  CHECK="$STAGE/pkgcheck"
  rm -rf "$CHECK"
  pkgutil --expand-full "$STAGE/Notchako.pkg" "$CHECK"
  if xattr -rl "$CHECK" | grep -q com.apple.quarantine; then
    echo "error: a file in the package still has a quarantine flag:" >&2
    xattr -rl "$CHECK" | grep com.apple.quarantine >&2
    exit 1
  fi
  rm -rf "$CHECK"
  cp "$STAGE/Notchako.pkg" "$OUT/"
  ditto "$APP" "$OUT/Notchako.app"
  echo "Made $OUT/Notchako.pkg."
  if (( UPLOAD )); then
    echo "Checking the package with Apple…"
    xcrun altool --validate-app "$STAGE/Notchako.pkg" "${AUTH[@]}"
    echo "Uploading to App Store Connect and waiting for processing (can take 10–30 min)…"
    xcrun altool --upload-package "$STAGE/Notchako.pkg" "${AUTH[@]}" --wait
    echo "Done. Notchako $VERSION ($BUILD) is in App Store Connect and TestFlight."
  else
    echo "Upload it with Transporter, or next time run: scripts/appstore.sh --upload"
  fi
else
  # Signed only for this Mac, with the sandbox on, so you can test it.
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign - "$APP"
  codesign --verify --strict "$APP"
  ditto "$APP" "$OUT/Notchako.app"
  echo "Built $OUT/Notchako.app (sandboxed test build for this Mac)."
fi
