#!/bin/bash
# Builds the Mac App Store version of Notchalant.
#
# The App Store version differs from the GitHub version (scripts/bundle.sh):
#   - runs in Apple's App Sandbox (Support/AppStore/Notchalant.entitlements)
#   - uses only public Apple APIs: music comes from Apple Music and Spotify
#     through Apple Events instead of the MediaRemote helper
#   - includes Apple's privacy manifest (Support/AppStore/PrivacyInfo.xcprivacy)
#   - is a universal app (Apple silicon + Intel)
#
# Test on this Mac (no Apple account needed):
#   scripts/appstore.sh
#   → build/AppStore/Notchalant.app, sandboxed and signed just for this Mac
#
# Make the package to upload to App Store Connect:
#   TEAM_ID=ABCDE12345 \
#   APP_IDENTITY="3rd Party Mac Developer Application: Your Name (ABCDE12345)" \
#   INSTALLER_IDENTITY="3rd Party Mac Developer Installer: Your Name (ABCDE12345)" \
#   PROFILE=~/Downloads/Notchalant_Mac_App_Store.provisionprofile \
#   scripts/appstore.sh
#   → build/AppStore/Notchalant.pkg (upload it with Apple's Transporter app)
#
# ("Apple Distribution: …" also works for APP_IDENTITY, and
#  "Mac Installer Distribution: …" for INSTALLER_IDENTITY.)
set -euo pipefail
cd "$(dirname "$0")/.."

SCRATCH="$HOME/Library/Caches/Notchalant-appstore-build"
# Assembled and signed outside iCloud-synced folders (iCloud adds hidden
# Finder tags that break the signature), then copied to build/AppStore.
STAGE="$SCRATCH/stage"
OUT=build/AppStore
APP="$STAGE/Notchalant.app"
ENTITLEMENTS=Support/AppStore/Notchalant.entitlements
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Support/Info.plist)
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Support/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Support/Info.plist)

echo "Building Notchalant $VERSION ($BUILD) for the Mac App Store…"
FLAGS=(-c release --arch arm64 --arch x86_64 -Xswiftc -DAPPSTORE --scratch-path "$SCRATCH")
swift build "${FLAGS[@]}"
BIN="$(swift build "${FLAGS[@]}" --show-bin-path)/Notchalant"

rm -rf "$STAGE" "$OUT"
mkdir -p "$OUT" "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Notchalant"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Support/AppStore/PrivacyInfo.xcprivacy "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
printf "APPL????" > "$APP/Contents/PkgInfo"

xattr -cr "$APP"

if [[ -n "${APP_IDENTITY:-}" ]]; then
  : "${TEAM_ID:?Set TEAM_ID (your 10-character Apple team ID)}"
  : "${PROFILE:?Set PROFILE (the Mac App Store provisioning profile you downloaded)}"
  : "${INSTALLER_IDENTITY:?Set INSTALLER_IDENTITY (your Mac installer certificate name)}"
  cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
  # The App Store also needs the app and team IDs inside the signature.
  SIGNED="$STAGE/signing.entitlements"
  cp "$ENTITLEMENTS" "$SIGNED"
  /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $TEAM_ID.$BUNDLE_ID" \
                          -c "Add :com.apple.developer.team-identifier string $TEAM_ID" "$SIGNED"
  codesign --force --options runtime --timestamp --entitlements "$SIGNED" --sign "$APP_IDENTITY" "$APP"
  rm "$SIGNED"
  codesign --verify --deep --strict --verbose=2 "$APP"
  productbuild --component "$APP" /Applications --sign "$INSTALLER_IDENTITY" "$STAGE/Notchalant.pkg"
  cp "$STAGE/Notchalant.pkg" "$OUT/"
  ditto "$APP" "$OUT/Notchalant.app"
  echo "Made $OUT/Notchalant.pkg. Upload it with the Transporter app."
else
  # Signed only for this Mac, with the sandbox on, so you can test it.
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign - "$APP"
  codesign --verify --strict "$APP"
  ditto "$APP" "$OUT/Notchalant.app"
  echo "Built $OUT/Notchalant.app (sandboxed test build for this Mac)."
fi
