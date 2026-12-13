#!/bin/bash
# Local validation build of the App Store variant that talks to companion apps
# (NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1). It checks that the
# variant builds, signs with the sandbox on and passes the distribution checks.
#
# It never uploads anything and has no upload option. Releasing this variant
# needs App Review to accept the companion integration first; until then the
# App Store release path stays scripts/appstore.sh, which is unchanged.
#
#   scripts/appstore-companions.sh [--native]
#   → build/AppStore-Companions/Notchako.app, sandboxed and signed just for this Mac
#
# --native builds for this Mac only instead of a universal app.
# NOTCHAKO_BUILD_ROOT moves all output (default: build/ in this repository).
set -euo pipefail
cd "$(dirname "$0")/.."

NATIVE=0
if [[ "${1:-}" == "--native" ]]; then NATIVE=1; shift; fi
if (( $# )); then echo "Usage: scripts/appstore-companions.sh [--native]" >&2; exit 2; fi
# This variant is an extension host: it compiles the shared SDK from the sibling
# Notchako-Extensions checkout unless a pinned commit is chosen instead.
if [[ -z "${NOTCHAKO_EXTENSIONKIT_URL:-}" ]]; then
  KIT="${NOTCHAKO_EXTENSIONKIT_PATH:-../Notchako-Extensions/Packages/NotchakoExtensionKit}"
  if [[ ! -f "$KIT/Package.swift" ]]; then
    echo "NotchakoExtensionKit not found at $KIT. Check out Notchako-Extensions next to this repository, or set NOTCHAKO_EXTENSIONKIT_PATH." >&2
    exit 1
  fi
fi

BUILD_ROOT="${NOTCHAKO_BUILD_ROOT:-$PWD/build}"
mkdir -p "$BUILD_ROOT"
BUILD_ROOT="$(cd "$BUILD_ROOT" && pwd)"
OUT="$BUILD_ROOT/AppStore-Companions"
SCRATCH="$OUT/swiftpm"
INFO=Configuration/AppStore-Companions-Info.plist
ENTITLEMENTS=Configuration/AppStore-Companions.entitlements
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$INFO")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$INFO")
# Assembled and signed outside synced folders (Finder tags break the signature).
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/notchako-appstore-companions.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Notchako.app"

echo "Building Notchako $VERSION ($BUILD), App Store variant with companions, for local validation…"
FLAGS=(-c release --scratch-path "$SCRATCH")
if (( ! NATIVE )); then FLAGS+=(--arch arm64 --arch x86_64); fi
NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift build "${FLAGS[@]}"
BIN="$(NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift build "${FLAGS[@]}" --show-bin-path)/Notchako"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Notchako"
cp "$INFO" "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Support/AppStore/PrivacyInfo.xcprivacy "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
printf "APPL????" > "$APP/Contents/PkgInfo"
xattr -cr "$APP"

# Signed only for this Mac, with the sandbox on. Without a Team ID there is no
# app group, so this build cannot reach release companions; it is for checks.
codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign - "$APP"
codesign --verify --strict "$APP"
scripts/verify-distribution.sh appstore-companions "$APP"

rm -rf "$OUT/Notchako.app"
ditto "$APP" "$OUT/Notchako.app"
echo "Built $OUT/Notchako.app (sandboxed local validation build; never uploaded)."
