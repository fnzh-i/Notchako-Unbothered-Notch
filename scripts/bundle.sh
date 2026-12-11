#!/bin/bash
# Builds a real macOS app (build/Notchalant.app) you can double-click
# or drag into /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
# The small helper that reads "Now Playing" (Spotify, Music, browsers...).
scripts/build-adapter.sh

APP=build/Notchalant.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp .build/release/Notchalant "$APP/Contents/MacOS/Notchalant"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Vendor/mediaremote-adapter/bin/mediaremote-adapter.pl "$APP/Contents/Resources/"
cp -R build/MediaRemoteAdapter.framework "$APP/Contents/Frameworks/"

# iCloud-synced folders add hidden file tags that break code signing.
xattr -cr "$APP"
codesign --force --sign - "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
codesign --force --sign - "$APP"

echo "Built $APP"
