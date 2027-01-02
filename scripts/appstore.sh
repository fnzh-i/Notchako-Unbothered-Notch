#!/bin/bash
# Builds the standalone sandboxed Mac App Store edition; never uploads or submits.
# With no signing environment it produces an ad-hoc app for local testing.
# Explicit owner signing environment can produce a distribution-signed package.
set -euo pipefail
if (( $# )); then echo "Usage: scripts/appstore.sh (build only; release is owner-managed)." >&2; exit 2; fi
cd "$(dirname "$0")/.."
fail() { echo "$*" >&2; exit 1; }
SIGNED=0
if [[ -n "${APP_IDENTITY:-}" || -n "${TEAM_ID:-}" || -n "${PROFILE:-}" || -n "${INSTALLER_IDENTITY:-}" ]]; then
  SIGNED=1
  [[ -n "${APP_IDENTITY:-}" && -n "${TEAM_ID:-}" && -n "${PROFILE:-}" && -n "${INSTALLER_IDENTITY:-}" ]] || fail "Provide all four signing inputs, or none for local validation."
  [[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || fail "Invalid team identifier."
  case "$APP_IDENTITY" in "Apple Distribution:"*|"3rd Party Mac Developer Application:"*) ;; *) fail "App Store application distribution identity required." ;; esac
  case "$INSTALLER_IDENTITY" in "Mac Installer Distribution:"*|"3rd Party Mac Developer Installer:"*) ;; *) fail "Mac installer distribution identity required." ;; esac
  [[ "$APP_IDENTITY" == *"($TEAM_ID)" && "$INSTALLER_IDENTITY" == *"($TEAM_ID)" ]] || fail "Signing identities must belong to the requested team."
  [[ -f "$PROFILE" && ! -L "$PROFILE" ]] || fail "Regular provisioning profile required."
fi
BUILD_ROOT="${NOTCHAKO_BUILD_ROOT:-$PWD/build}"
mkdir -p "$BUILD_ROOT"
BUILD_ROOT="$(cd "$BUILD_ROOT" && pwd -P)"
OUT="$BUILD_ROOT/AppStore"
[[ ! -L "$OUT" ]] || fail "Linked output directory refused."
mkdir -p "$OUT"
for DEST in "$OUT/Notchako-AppStore-Validation.zip" "$OUT/Notchako.pkg"; do
  [[ ! -L "$DEST" && ( ! -e "$DEST" || -f "$DEST" ) ]] || fail "Archive destination must be a regular file."
done
[[ ! -L "$OUT/Notchako.app" && ( ! -e "$OUT/Notchako.app" || -d "$OUT/Notchako.app" ) ]] || fail "App destination must be a directory."
LOCK="$OUT/.package.lock"
mkdir "$LOCK" || fail "Another Store packaging operation is active."
STAGE=""
CANDIDATE=""
cleanup() {
  # These paths are created by this invocation with mktemp.
  [[ -z "$STAGE" ]] || rm -rf "$STAGE"
  if [[ -n "$CANDIDATE" && -e "$CANDIDATE/previous.app" && ! -e "$OUT/Notchako.app" ]]; then
    mv "$CANDIDATE/previous.app" "$OUT/Notchako.app" || return
  fi
  [[ -z "$CANDIDATE" ]] || rm -rf "$CANDIDATE"
  rmdir "$LOCK" 2>/dev/null || true
}
trap cleanup EXIT
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/notchako-store.XXXXXX")"
chmod 700 "$STAGE"
APP="$STAGE/Notchako.app"
ENTITLEMENTS=Support/AppStore/Notchako.entitlements
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Support/Info.plist)
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Support/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Support/Info.plist)
[[ "$BUNDLE_ID" == dev.fnsh.notchako ]] || fail "Wrong Store app identity."
# A distribution package always builds against a fresh scratch; local validation
# may reuse its isolated scratch for faster iterations.
SCRATCH="$BUILD_ROOT/AppStore-swiftpm"
if (( SIGNED )); then
  SCRATCH="$STAGE/swiftpm"
  cp -X "$PROFILE" "$STAGE/embedded.provisionprofile"
  security cms -D -i "$STAGE/embedded.provisionprofile" > "$STAGE/profile.plist" || fail "Cannot decode provisioning profile."
  python3 Distribution/validate_store_profile.py "$STAGE/profile.plist" "$TEAM_ID" "$BUNDLE_ID"
fi
echo "Building Notchako $VERSION ($BUILD) for the Mac App Store…"
FLAGS=(-c release --arch arm64 --arch x86_64 -Xswiftc -DAPPSTORE --scratch-path "$SCRATCH")
NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=0 swift build "${FLAGS[@]}"
BIN="$(NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=0 swift build "${FLAGS[@]}" --show-bin-path)/Notchako"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Notchako"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Support/AppStore/PrivacyInfo.xcprivacy "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
python3 Distribution/notices.py copy appstore disabled "$APP/Contents/Resources"
printf "APPL????" > "$APP/Contents/PkgInfo"
xattr -cr "$APP"

if (( SIGNED )); then
  cp -X "$STAGE/embedded.provisionprofile" "$APP/Contents/embedded.provisionprofile"
  cmp -s "$STAGE/embedded.provisionprofile" "$APP/Contents/embedded.provisionprofile" || fail "Embedded profile changed."
  SIGNING_ENTITLEMENTS="$STAGE/signing.entitlements"
  cp "$ENTITLEMENTS" "$SIGNING_ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $TEAM_ID.$BUNDLE_ID" \
                          -c "Add :com.apple.developer.team-identifier string $TEAM_ID" "$SIGNING_ENTITLEMENTS"
  xattr -cr "$APP"
  codesign --force --options runtime --timestamp --entitlements "$SIGNING_ENTITLEMENTS" --sign "$APP_IDENTITY" "$APP"
  scripts/verify-distribution.sh appstore "$APP" --release "$TEAM_ID"
  codesign -d --extract-certificates="$STAGE/cert-" "$APP" 2>/dev/null
  python3 Distribution/validate_store_profile.py "$STAGE/profile.plist" "$TEAM_ID" "$BUNDLE_ID" --leaf "$STAGE/cert-0"
  productbuild --component "$APP" /Applications --sign "$INSTALLER_IDENTITY" "$STAGE/Notchako.pkg"
  pkgutil --check-signature "$STAGE/Notchako.pkg" > "$STAGE/pkg-signature.txt" || fail "Installer signature inspection failed."
  grep -Fq "$INSTALLER_IDENTITY" "$STAGE/pkg-signature.txt" || fail "Installer signer does not match the requested identity."
  CHECK="$STAGE/pkgcheck"
  pkgutil --expand-full "$STAGE/Notchako.pkg" "$CHECK"
  # No grep pipeline: a scanner failure or SIGPIPE can never mean a clean result.
  xattr -rl "$CHECK" > "$STAGE/package-xattrs.txt" || fail "Cannot inspect expanded package attributes."
  if grep -q com.apple.quarantine "$STAGE/package-xattrs.txt"; then fail "Quarantine attribute present in installer payload."; fi
  find "$CHECK" -type d -name Notchako.app -print0 > "$STAGE/apps.txt"
  COUNT=0
  while IFS= read -r -d '' PACKAGED; do
    COUNT=$((COUNT + 1))
    scripts/verify-distribution.sh appstore "$PACKAGED" --release "$TEAM_ID"
    cmp -s "$STAGE/embedded.provisionprofile" "$PACKAGED/Contents/embedded.provisionprofile" || fail "Packaged profile changed."
  done < "$STAGE/apps.txt"
  [[ "$COUNT" == 1 ]] || fail "Expected exactly one verified app in package payload."
else
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign - "$APP"
  scripts/verify-distribution.sh appstore "$APP"
fi

# Publish only a verified ZIP/package from a temporary candidate on the output
# filesystem. Do not delete the last good package or other outputs on failure.
ZIP=Notchako-AppStore-Validation.zip
ditto -c -k --norsrc --keepParent "$APP" "$STAGE/$ZIP"
mkdir "$STAGE/readback"
ditto -x -k "$STAGE/$ZIP" "$STAGE/readback"
if (( SIGNED )); then
  scripts/verify-distribution.sh appstore "$STAGE/readback/Notchako.app" --release "$TEAM_ID"
else
  scripts/verify-distribution.sh appstore "$STAGE/readback/Notchako.app"
fi
CANDIDATE="$(mktemp -d "$OUT/.candidate.XXXXXX")"
cp -X "$STAGE/$ZIP" "$CANDIDATE/$ZIP"
cmp -s "$STAGE/$ZIP" "$CANDIDATE/$ZIP" || fail "ZIP copy mismatch."
if (( SIGNED )); then
  cp -X "$STAGE/Notchako.pkg" "$CANDIDATE/Notchako.pkg"
  cmp -s "$STAGE/Notchako.pkg" "$CANDIDATE/Notchako.pkg" || fail "Package copy mismatch."
fi
ditto "$APP" "$CANDIDATE/Notchako.app"
# Reject symlinks instead of following a linked output. All previous artifacts
# remain intact until the verified candidates are ready.
for DEST in "$OUT/$ZIP" "$OUT/Notchako.pkg"; do
  [[ ! -L "$DEST" && ( ! -e "$DEST" || -f "$DEST" ) ]] || fail "Archive destination must be a regular file."
done
[[ ! -L "$OUT/Notchako.app" && ( ! -e "$OUT/Notchako.app" || -d "$OUT/Notchako.app" ) ]] || fail "App destination must be a directory."
if [[ -e "$OUT/Notchako.app" ]]; then mv "$OUT/Notchako.app" "$CANDIDATE/previous.app"; fi
if ! mv "$CANDIDATE/Notchako.app" "$OUT/Notchako.app"; then
  [[ ! -e "$CANDIDATE/previous.app" ]] || mv "$CANDIDATE/previous.app" "$OUT/Notchako.app"
  fail "Cannot replace convenience app."
fi
mv -f "$CANDIDATE/$ZIP" "$OUT/$ZIP"
if (( SIGNED )); then
  mv -f "$CANDIDATE/Notchako.pkg" "$OUT/Notchako.pkg"
  echo "Verified distribution package: $OUT/Notchako.pkg (release is owner-managed)."
else
  echo "Local ad-hoc validation only; any earlier signed package is unchanged."
fi
echo "Verified ZIP: $OUT/$ZIP (extract outside synced folders for use)."
echo "Convenience app: $OUT/Notchako.app"
