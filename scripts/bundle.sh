#!/bin/bash
# Builds a real macOS app (build/Notchako.app) you can double-click
# or drag into /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

NOTCHAKO_EDITION=legacy NOTCHAKO_APPSTORE_COMPANIONS=0 swift build -c release
# The small helper that reads "Now Playing" (Spotify, Music, browsers...).
scripts/build-adapter.sh

APP=build/Notchako.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp .build/release/Notchako "$APP/Contents/MacOS/Notchako"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Vendor/mediaremote-adapter/bin/mediaremote-adapter.pl "$APP/Contents/Resources/"
cp -R build/MediaRemoteAdapter.framework "$APP/Contents/Frameworks/"
python3 Distribution/notices.py copy legacy disabled "$APP/Contents/Resources"

# iCloud-synced folders add hidden file tags that break code signing.
xattr -cr "$APP"
codesign --force --sign - "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
codesign --force --sign - "$APP"

echo "Built $APP"
