#!/bin/bash
# Local packaging by default. Signing does not submit or notarize anything.
#
#   scripts/direct.sh [--native] [--debug]
#
# --native builds for this Mac only instead of a universal app.
# --debug builds the debug configuration for local trials with companion apps:
# debug builds accept unsigned companions of the same user, release builds only
# trust companions signed by the same team. Never distribute a debug build.
#
# DIRECT_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" signs with a
# Developer ID and adds the app group "<TEAM_ID>.dev.fnsh.notchako", which is how
# companions find this app. TEAM_ID comes from the environment or, when unset,
# from the brackets at the end of the identity. Ad-hoc builds get no app group.
#
# NOTCHAKO_BUILD_ROOT moves all output (default: build/ in this repository).
set -euo pipefail
cd "$(dirname "$0")/.."

usage() { echo "Usage: scripts/direct.sh [--native] [--debug]" >&2; exit 2; }
NATIVE=0
CONFIGURATION=release
while (( $# )); do
  case "$1" in
    --native) NATIVE=1 ;;
    --debug) CONFIGURATION=debug ;;
    *) usage ;;
  esac
  shift
done
IDENTITY="${DIRECT_SIGN_IDENTITY:--}"
if [[ "$IDENTITY" != "-" && "$IDENTITY" != "Developer ID Application:"* ]]; then
  echo "DIRECT_SIGN_IDENTITY must name a Developer ID Application certificate." >&2; exit 2
fi
if [[ "$IDENTITY" != "-" && "$CONFIGURATION" == debug ]]; then
  echo "Debug builds trust unsigned companions, so they are only signed ad-hoc. Drop --debug or DIRECT_SIGN_IDENTITY." >&2; exit 2
fi
TEAM=""
if [[ "$IDENTITY" != "-" ]]; then
  BRACKETS=""
  if [[ "$IDENTITY" =~ \(([^()]*)\)$ ]]; then BRACKETS="${BASH_REMATCH[1]}"; fi
  TEAM="${TEAM_ID:-$BRACKETS}"
  if [[ ! "$TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
    echo "Set TEAM_ID to the 10 character Team ID, or use an identity that ends in (TEAMID)." >&2; exit 2
  fi
  if [[ -n "$BRACKETS" && "$BRACKETS" != "$TEAM" ]]; then
    echo "DIRECT_SIGN_IDENTITY belongs to a different team than TEAM_ID." >&2; exit 2
  fi
fi
if [[ -n "$TEAM" && "$NATIVE" == 0 ]]; then
  [[ "${NOTCHAKO_EXTENSIONKIT_URL:-}" == "https://github.com/fnzh-i/Notchako-Extensions.git" &&
     "${NOTCHAKO_EXTENSIONKIT_REVISION:-}" =~ ^[a-fA-F0-9]{40}$ ]] || {
    echo "Universal Developer ID release requires the canonical SDK repository and full commit revision." >&2; exit 2;
  }
fi
# Direct is an extension host: it compiles the shared SDK from the sibling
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
if [[ "$CONFIGURATION" == debug ]]; then
  OUT="$BUILD_ROOT/Direct-Debug"
  ZIP_NAME=Notchako-Direct-Debug.zip
elif [[ -n "$TEAM" && "$NATIVE" == 0 ]]; then
  OUT="$BUILD_ROOT/Direct-Release"
  ZIP_NAME=Notchako-Direct.zip
else
  OUT="$BUILD_ROOT/Direct"
  ZIP_NAME=Notchako-Direct.zip
fi
SCRATCH="$BUILD_ROOT/Direct/swiftpm"
OUT_APP="$OUT/Notchako Direct.app"
OUT_ZIP="$OUT/$ZIP_NAME"
[[ ! -L "$OUT" ]] || { echo "Linked Direct output refused." >&2; exit 1; }
mkdir -p "$OUT"
[[ ! -L "$OUT_ZIP" && ( ! -e "$OUT_ZIP" || -f "$OUT_ZIP" ) ]] || { echo "Direct archive destination must be a regular file." >&2; exit 1; }
[[ ! -L "$OUT_APP" && ( ! -e "$OUT_APP" || -d "$OUT_APP" ) ]] || { echo "Direct app destination must be a directory." >&2; exit 1; }
LOCK="$BUILD_ROOT/.direct-package.lock"
mkdir "$LOCK" || { echo "Another Direct packaging operation is active." >&2; exit 1; }
STAGE=""
CANDIDATE=""
cleanup() { [[ -z "$STAGE" ]] || rm -rf "$STAGE"; if [[ -n "$CANDIDATE" && -e "$CANDIDATE/previous.app" && ! -e "$OUT_APP" ]]; then mv "$CANDIDATE/previous.app" "$OUT_APP" || return; fi; [[ -z "$CANDIDATE" ]] || rm -rf "$CANDIDATE"; rmdir "$LOCK" 2>/dev/null || true; }
trap cleanup EXIT
# Sign outside synced folders: Finder tags added during assembly invalidate signatures.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/notchako-direct.XXXXXX")"
APP="$STAGE/Notchako Direct.app"
if [[ -n "$TEAM" && "$NATIVE" == 0 ]]; then SCRATCH="$STAGE/swiftpm"; fi
# Same linker flags as scripts/appstore.sh, so every edition records the same
# SDK version and gets the same system behaviour and look.
FLAGS=(-c "$CONFIGURATION" --scratch-path "$SCRATCH")
if (( ! NATIVE )); then FLAGS+=(--arch arm64 --arch x86_64); fi
NOTCHAKO_EDITION=direct NOTCHAKO_APPSTORE_COMPANIONS=0 swift build "${FLAGS[@]}"
BIN="$(NOTCHAKO_EDITION=direct NOTCHAKO_APPSTORE_COMPANIONS=0 swift build "${FLAGS[@]}" --show-bin-path)/Notchako"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Notchako"
if [[ "$CONFIGURATION" == release ]]; then
  # Drop local symbol tables (about 60% of the binary); global symbols stay for crash logs.
  strip -x "$APP/Contents/MacOS/Notchako"
fi
cp Configuration/Direct-Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/"
cp Support/AppStore/PrivacyInfo.xcprivacy "$APP/Contents/Resources/"
xattr -cr "$APP"
# The app group needs the Team ID, so it goes into a copy, never the file in the repository.
ENTITLEMENTS="$STAGE/Direct.entitlements"
cp Configuration/Direct.entitlements "$ENTITLEMENTS"
if [[ -n "$TEAM" ]]; then
  /usr/libexec/PlistBuddy -c 'Add :com.apple.security.application-groups array' \
    -c "Add :com.apple.security.application-groups:0 string $TEAM.dev.fnsh.notchako" "$ENTITLEMENTS" >/dev/null
fi
SIGN=(--force --options runtime --sign "$IDENTITY")
[[ "$IDENTITY" == "-" ]] || SIGN+=(--timestamp)
codesign "${SIGN[@]}" --entitlements "$ENTITLEMENTS" "$APP"
VERIFY=()
if [[ "$CONFIGURATION" == debug ]]; then VERIFY=(--debug); elif [[ -n "$TEAM" && "$NATIVE" == 0 ]]; then VERIFY=(--release "$TEAM"); fi
scripts/verify-distribution.sh direct "$APP" "${VERIFY[@]+"${VERIFY[@]}"}"
# ZIP bytes remain stable even if a sync provider later attaches FinderInfo to
# the ZIP file itself. Never archive the convenience copy in the synced checkout.
ditto -c -k --norsrc --keepParent "$APP" "$STAGE/$ZIP_NAME"
mkdir "$STAGE/readback"
ditto -x -k "$STAGE/$ZIP_NAME" "$STAGE/readback"
scripts/verify-distribution.sh direct "$STAGE/readback/Notchako Direct.app" "${VERIFY[@]+"${VERIFY[@]}"}"
[[ ! -L "$OUT_ZIP" && ( ! -e "$OUT_ZIP" || -f "$OUT_ZIP" ) && ! -L "$OUT_APP" && ( ! -e "$OUT_APP" || -d "$OUT_APP" ) ]] || { echo "Invalid Direct artifact destination." >&2; exit 1; }
CANDIDATE="$(mktemp -d "$OUT/.candidate.XXXXXX")"
cp -X "$STAGE/$ZIP_NAME" "$CANDIDATE/$ZIP_NAME"
cmp -s "$STAGE/$ZIP_NAME" "$CANDIDATE/$ZIP_NAME" || { echo "ZIP copy mismatch." >&2; exit 1; }
ditto "$APP" "$CANDIDATE/Notchako Direct.app"
mv -f "$CANDIDATE/$ZIP_NAME" "$OUT_ZIP"
echo "Verified canonical ZIP: $OUT_ZIP"
shasum -a 256 "$OUT_ZIP"
if [[ -e "$OUT_APP" ]]; then mv "$OUT_APP" "$CANDIDATE/previous.app"; fi
if ! mv "$CANDIDATE/Notchako Direct.app" "$OUT_APP"; then
  [[ ! -e "$CANDIDATE/previous.app" ]] || mv "$CANDIDATE/previous.app" "$OUT_APP"
  exit 1
fi
echo "Convenience copy: $OUT_APP (sync metadata can invalidate this copy; extract the ZIP outside synced folders)."
if [[ "$CONFIGURATION" == debug ]]; then
  echo "Debug build for local trials with companion apps: it accepts unsigned companions of the same user. Never distribute it."
fi
if [[ "$IDENTITY" == "-" ]]; then
  echo "Local ad-hoc build only. Developer ID signing and notarization are required before distribution."
elif (( NATIVE )); then
  echo "Developer ID signed local native validation only; not a universal release or notarized."
else
  echo "Developer ID signed with app group $TEAM.dev.fnsh.notchako. Not submitted or notarized. See Distribution/README.md."
fi
