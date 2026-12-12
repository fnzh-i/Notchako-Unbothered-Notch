#!/bin/bash
# Local packaging by default. Signing does not submit or notarize anything.
set -euo pipefail
cd "$(dirname "$0")/.."

NATIVE=0
if [[ "${1:-}" == "--native" ]]; then NATIVE=1; shift; fi
if (( $# )); then echo "Usage: scripts/direct.sh [--native]" >&2; exit 2; fi
IDENTITY="${DIRECT_SIGN_IDENTITY:--}"
if [[ "$IDENTITY" != "-" && "$IDENTITY" != "Developer ID Application:"* ]]; then
  echo "DIRECT_SIGN_IDENTITY must name a Developer ID Application certificate." >&2; exit 2
fi
SCRATCH="$PWD/build/Direct/swiftpm"
OUT_APP="$PWD/build/Direct/Notchako Direct.app"
OUT_ZIP="$PWD/build/Direct/Notchako-Direct.zip"
# Sign outside synced folders: Finder tags added during assembly invalidate signatures.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/notchako-direct.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Notchako Direct.app"
FLAGS=(-c release --scratch-path "$SCRATCH")
if (( ! NATIVE )); then FLAGS+=(--arch arm64 --arch x86_64); fi
NOTCHAKO_EDITION=direct swift build "${FLAGS[@]}"
BIN="$(NOTCHAKO_EDITION=direct swift build "${FLAGS[@]}" --show-bin-path)/Notchako"
# Preserve the existing Direct music implementation; don't weaken runtime protections.
scripts/build-adapter.sh
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Notchako"
# Drop local symbol tables (about 60% of the binary); global symbols stay for crash logs.
strip -x "$APP/Contents/MacOS/Notchako"
cp Configuration/Direct-Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/"
cp Support/AppStore/PrivacyInfo.xcprivacy "$APP/Contents/Resources/"
cp Vendor/mediaremote-adapter/bin/mediaremote-adapter.pl "$APP/Contents/Resources/"
cp -R build/MediaRemoteAdapter.framework "$APP/Contents/Frameworks/"
xattr -cr "$APP"
SIGN=(--force --options runtime --sign "$IDENTITY")
[[ "$IDENTITY" == "-" ]] || SIGN+=(--timestamp)
codesign "${SIGN[@]}" "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
codesign "${SIGN[@]}" --entitlements Configuration/Direct.entitlements "$APP"
scripts/verify-distribution.sh direct "$APP"
# ZIP bytes remain stable even if a sync provider later attaches FinderInfo to
# the ZIP file itself. Never archive the convenience copy in the synced checkout.
ditto -c -k --norsrc --keepParent "$APP" "$STAGE/Notchako-Direct.zip"
cp -X "$STAGE/Notchako-Direct.zip" "$OUT_ZIP"
mkdir "$STAGE/readback"
ditto -x -k "$OUT_ZIP" "$STAGE/readback"
scripts/verify-distribution.sh direct "$STAGE/readback/Notchako Direct.app"
echo "Verified canonical ZIP: $OUT_ZIP"
shasum -a 256 "$OUT_ZIP"
rm -rf "$OUT_APP"
ditto "$APP" "$OUT_APP"
echo "Convenience copy: $OUT_APP (sync metadata can invalidate this copy; extract the ZIP outside synced folders)."
if [[ "$IDENTITY" == "-" ]]; then
  echo "Local ad-hoc build only. Developer ID signing and notarization are required before distribution."
else
  echo "Developer ID signed. Not submitted or notarized. See Distribution/README.md."
fi
