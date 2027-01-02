#!/bin/bash
# Local validation build of the App Store variant that talks to companion apps
# (NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1). It checks that the
# variant builds, signs with the sandbox on and passes the distribution checks.
#
# It never uploads anything and has no upload option. Releasing this variant
# needs App Review to accept the companion integration first; until then the
# standalone App Store packaging stays scripts/appstore.sh (build only).
#
#   scripts/appstore-companions.sh [--native]
#   → build/AppStore-Companions/Notchako.app, sandboxed and signed just for this Mac
#
# --native builds for this Mac only instead of a universal app.
#
# APPSTORE_COMPANIONS_SIGN_IDENTITY="Apple Distribution: Name (TEAMID)" signs with
# that certificate instead of ad-hoc and adds the app group
# "<TEAM_ID>.dev.fnsh.notchako", which is how companions find this app. It also
# accepts "Apple Development: …" and "3rd Party Mac Developer Application: …".
# TEAM_ID comes from the environment or, for distribution identities, from the
# brackets at the end of the identity (an Apple Development identity has a
# personal ID there, so it needs TEAM_ID). Ad-hoc builds get no app group.
#
# NOTCHAKO_BUILD_ROOT moves all output (default: build/ in this repository).
set -euo pipefail
cd "$(dirname "$0")/.."

NATIVE=0
if [[ "${1:-}" == "--native" ]]; then NATIVE=1; shift; fi
if (( $# )); then echo "Usage: scripts/appstore-companions.sh [--native]" >&2; exit 2; fi
IDENTITY="${APPSTORE_COMPANIONS_SIGN_IDENTITY:--}"
case "$IDENTITY" in
  -|"Apple Development:"*|"Apple Distribution:"*|"3rd Party Mac Developer Application:"*) ;;
  *) echo "APPSTORE_COMPANIONS_SIGN_IDENTITY must name an Apple Development, Apple Distribution or 3rd Party Mac Developer Application certificate." >&2; exit 2 ;;
esac
TEAM=""
if [[ "$IDENTITY" != "-" ]]; then
  BRACKETS=""
  if [[ "$IDENTITY" != "Apple Development:"* && "$IDENTITY" =~ \(([^()]*)\)$ ]]; then BRACKETS="${BASH_REMATCH[1]}"; fi
  TEAM="${TEAM_ID:-$BRACKETS}"
  if [[ ! "$TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
    echo "Set TEAM_ID to the 10 character Team ID, or use a distribution identity that ends in (TEAMID)." >&2; exit 2
  fi
  if [[ -n "$BRACKETS" && "$BRACKETS" != "$TEAM" ]]; then
    echo "APPSTORE_COMPANIONS_SIGN_IDENTITY belongs to a different team than TEAM_ID." >&2; exit 2
  fi
fi
# Extension hosts use Package.swift's reviewed official SDK revision by default.
# Overrides are explicit and mutually exclusive; signing must use the reviewed
# revision (including its reviewed license), never an arbitrary working copy.
SDK_URL="${NOTCHAKO_EXTENSIONKIT_URL:-}"
SDK_REV="${NOTCHAKO_EXTENSIONKIT_REVISION:-}"
KIT="${NOTCHAKO_EXTENSIONKIT_PATH:-}"
if [[ ( -n "$SDK_URL" && -z "$SDK_REV" ) || ( -z "$SDK_URL" && -n "$SDK_REV" ) ||
      ( -n "$KIT" && -n "$SDK_URL" ) ]]; then
  echo "Choose an explicit SDK path or both SDK URL and full revision, not a mixture." >&2; exit 2
fi
if [[ -n "$SDK_URL" && ( "$SDK_URL" != "https://github.com/fnzh-i/Notchako-Extensions.git" ||
                           ! "$SDK_REV" =~ ^[a-fA-F0-9]{40}$ ) ]]; then
  echo "Remote SDK override requires the canonical repository and full commit revision." >&2; exit 2
fi
if [[ -n "$TEAM" && ( -n "$KIT" || ( -n "$SDK_REV" && "$SDK_REV" != "c4f044518268cef392fada0f763744e52a8ef535" ) ) ]]; then
  echo "Signed builds require the reviewed SDK revision; development overrides are ad-hoc only." >&2; exit 2
fi
if [[ -n "$KIT" && ! -f "$KIT/Package.swift" ]]; then
  echo "NotchakoExtensionKit not found at explicit SDK path $KIT." >&2; exit 1
fi

BUILD_ROOT="${NOTCHAKO_BUILD_ROOT:-$PWD/build}"
mkdir -p "$BUILD_ROOT"
BUILD_ROOT="$(cd "$BUILD_ROOT" && pwd)"
OUT="$BUILD_ROOT/AppStore-Companions"
SCRATCH="$OUT/swiftpm"
INFO=Configuration/AppStore-Companions-Info.plist
# This variant links the SDK, whose uses of required-reason APIs the shipped
# manifest does not describe, so it has its own privacy manifest.
PRIVACY=Support/AppStore-Companions/PrivacyInfo.xcprivacy
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$INFO")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$INFO")
# Assembled and signed outside synced folders (Finder tags break the signature).
[[ ! -L "$OUT" ]] || { echo "Linked companion output refused." >&2; exit 1; }
mkdir -p "$OUT"
[[ ! -L "$OUT/Notchako.app" && ( ! -e "$OUT/Notchako.app" || -d "$OUT/Notchako.app" ) ]] || { echo "Companion app destination must be a directory." >&2; exit 1; }
LOCK="$OUT/.package.lock"
mkdir "$LOCK" || { echo "Another companion validation is active." >&2; exit 1; }
STAGE=""
CANDIDATE=""
cleanup() { [[ -z "$STAGE" ]] || rm -rf "$STAGE"; if [[ -n "$CANDIDATE" && -e "$CANDIDATE/previous.app" && ! -e "$OUT/Notchako.app" ]]; then mv "$CANDIDATE/previous.app" "$OUT/Notchako.app" || return; fi; [[ -z "$CANDIDATE" ]] || rm -rf "$CANDIDATE"; rmdir "$LOCK" 2>/dev/null || true; }
trap cleanup EXIT
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/notchako-appstore-companions.XXXXXX")"
APP="$STAGE/Notchako.app"

echo "Building Notchako $VERSION ($BUILD), App Store variant with companions, for local validation…"
# Same linker flags as scripts/appstore.sh, so every edition records the same
# SDK version and gets the same system behaviour and look.
FLAGS=(-c release --scratch-path "$SCRATCH")
if (( ! NATIVE )); then FLAGS+=(--arch arm64 --arch x86_64); fi
NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift build "${FLAGS[@]}"
BIN="$(NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift build "${FLAGS[@]}" --show-bin-path)/Notchako"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Notchako"
# Drop local symbol tables (about 60% of the binary); global symbols stay for crash logs.
strip -x "$APP/Contents/MacOS/Notchako"
cp "$INFO" "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp "$PRIVACY" "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
python3 Distribution/notices.py copy appstore-companions disabled "$APP/Contents/Resources" --sdk-source "${KIT:-$SCRATCH/checkouts/Notchako-Extensions}"
printf "APPL????" > "$APP/Contents/PkgInfo"
xattr -cr "$APP"

# The app group needs the Team ID, so it goes into a copy, never the file in the repository.
ENTITLEMENTS="$STAGE/AppStore-Companions.entitlements"
cp Configuration/AppStore-Companions.entitlements "$ENTITLEMENTS"
if [[ -n "$TEAM" ]]; then
  /usr/libexec/PlistBuddy -c 'Add :com.apple.security.application-groups array' \
    -c "Add :com.apple.security.application-groups:0 string $TEAM.dev.fnsh.notchako" "$ENTITLEMENTS" >/dev/null
fi
codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
if [[ -n "$TEAM" ]]; then
  # The group must belong to the team that really signed the app.
  SIGNED_TEAM="$(codesign -d --verbose=2 "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  if [[ "$SIGNED_TEAM" != "$TEAM" ]]; then
    echo "The certificate belongs to team ${SIGNED_TEAM:-none}, not TEAM_ID $TEAM." >&2; exit 1
  fi
fi
scripts/verify-distribution.sh appstore-companions "$APP"

[[ ! -L "$OUT/Notchako.app" && ( ! -e "$OUT/Notchako.app" || -d "$OUT/Notchako.app" ) ]] || { echo "Invalid companion app destination." >&2; exit 1; }
CANDIDATE="$(mktemp -d "$OUT/.candidate.XXXXXX")"
ditto "$APP" "$CANDIDATE/Notchako.app"
if [[ -e "$OUT/Notchako.app" ]]; then mv "$OUT/Notchako.app" "$CANDIDATE/previous.app"; fi
if ! mv "$CANDIDATE/Notchako.app" "$OUT/Notchako.app"; then
  [[ ! -e "$CANDIDATE/previous.app" ]] || mv "$CANDIDATE/previous.app" "$OUT/Notchako.app"
  exit 1
fi
if [[ "$IDENTITY" == "-" ]]; then
  if [[ -n "${TEAM_ID:-}" ]]; then echo "TEAM_ID is ignored without APPSTORE_COMPANIONS_SIGN_IDENTITY."; fi
  echo "Built $OUT/Notchako.app (sandboxed local validation build; never uploaded)."
  echo "Ad-hoc signed, so it has no app group and cannot reach release companions."
else
  echo "Built $OUT/Notchako.app, signed for team $TEAM with app group $TEAM.dev.fnsh.notchako (local validation build; never uploaded)."
fi
