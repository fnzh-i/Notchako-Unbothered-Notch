#!/bin/bash
# Builds the standalone sandboxed Mac App Store edition; never uploads or submits.
# With no signing environment it produces an ad-hoc app for local testing.
# Explicit owner signing environment can produce a distribution-signed package.
set -euo pipefail
if (( $# )); then echo "Usage: scripts/appstore.sh (build only; release is owner-managed)." >&2; exit 2; fi
cd "$(dirname "$0")/.."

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
NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=0 swift build "${FLAGS[@]}"
BIN="$(NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=0 swift build "${FLAGS[@]}" --show-bin-path)/Notchako"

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
  scripts/verify-distribution.sh appstore "$APP" --release "$TEAM_ID"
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
  echo "Package verified; release is owner-managed."
else
  # Signed only for this Mac, with the sandbox on, so you can test it.
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign - "$APP"
  scripts/verify-distribution.sh appstore "$APP"
  ditto "$APP" "$OUT/Notchako.app"
  echo "Built $OUT/Notchako.app (sandboxed test build for this Mac)."
fi
