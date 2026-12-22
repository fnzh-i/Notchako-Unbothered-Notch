#!/bin/bash
# Read-only inspection of a built app. Never signs, uploads, or launches it.
# Default verifies local release-configuration artifacts, including ad-hoc test builds.
# --debug explicitly accepts a Direct debug artifact; --release TEAM requires
# universal distribution signing for the named team (not App Review/notarization).
set -euo pipefail
usage() { echo "Usage: scripts/verify-distribution.sh appstore|appstore-companions|direct /path/to/App.app [--debug|--release TEAM]" >&2; exit 2; }
(( $# >= 2 )) || usage
EDITION="$1"; INPUT="$2"; shift 2
MODE=release
EXPECTED_TEAM=""
if (( $# )); then
  case "$1" in
    --debug) [[ $# == 1 && "$EDITION" == direct ]] || usage; MODE=debug ;;
    --release) [[ $# == 2 && "$EDITION" != appstore-companions && "$2" =~ ^[A-Z0-9]{10}$ ]] || usage; EXPECTED_TEAM="$2" ;;
    *) usage ;;
  esac
fi
case "$EDITION" in
  appstore) EXPECTED=dev.fnsh.notchako; TEMPLATE=Support/AppStore/Notchako.entitlements; PRIVACY=Support/AppStore/PrivacyInfo.xcprivacy ;;
  appstore-companions) EXPECTED=dev.fnsh.notchako; TEMPLATE=Configuration/AppStore-Companions.entitlements; PRIVACY=Support/AppStore-Companions/PrivacyInfo.xcprivacy ;;
  direct) EXPECTED=dev.fnsh.notchako.direct; TEMPLATE=Configuration/Direct.entitlements; PRIVACY=Support/AppStore/PrivacyInfo.xcprivacy ;;
  *) usage ;;
esac
fail() { echo "$*" >&2; exit 1; }
[[ -d "$INPUT" && ! -L "$INPUT" ]] || fail "Missing or linked application"
APP="$(cd "$INPUT" && pwd -P)"
cd "$(dirname "$0")/.."
BIN="$APP/Contents/MacOS/Notchako"
[[ -f "$BIN" && ! -L "$BIN" ]] || fail "Missing or linked executable"
INFO="$APP/Contents/Info.plist"
[[ -f "$INFO" && ! -L "$INFO" ]] || fail "Missing or linked Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO")" == "$EXPECTED" ]] || fail "Wrong bundle identifier"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$INFO")" == Notchako ]] || fail "Wrong CFBundleExecutable"
codesign --verify --deep --strict --all-architectures "$APP"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ARCHS="$(lipo -archs "$BIN")" || fail "Cannot inspect executable architectures"
[[ -n "$ARCHS" ]] || fail "No executable architectures"
for ARCH in $ARCHS; do
  [[ "$ARCH" == arm64 || "$ARCH" == x86_64 ]] || fail "Unexpected architecture"
done
if [[ -n "$EXPECTED_TEAM" ]]; then
  [[ "$(printf '%s\n' $ARCHS | sort | tr '\n' ' ')" == "arm64 x86_64 " ]] || fail "Distribution requires a universal executable"
fi
for ARCH in $ARCHS; do
  codesign -d --arch "$ARCH" --verbose=4 --entitlements :- "$APP" > "$TMP/entitlements.plist" 2> "$TMP/signature.txt" || fail "Cannot inspect code signature for $ARCH"
  [[ -s "$TMP/entitlements.plist" ]] || fail "Missing signed entitlements"
  grep -q 'flags=.*runtime' "$TMP/signature.txt" || fail "Hardened Runtime is missing"
  TEAM="$(sed -n 's/^TeamIdentifier=//p' "$TMP/signature.txt")"
  [[ "$TEAM" != "not set" ]] || TEAM=""
  [[ -z "$TEAM" || "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || fail "Invalid signature team"
  if [[ "$MODE" == debug && -n "$TEAM" ]]; then fail "Debug must be ad-hoc"; fi
  if [[ -n "$EXPECTED_TEAM" ]]; then
    [[ "$TEAM" == "$EXPECTED_TEAM" ]] || fail "Signature belongs to a different team"
    grep -q '^Timestamp=.' "$TMP/signature.txt" || fail "Secure distribution timestamp is missing"
    if [[ "$EDITION" == direct ]]; then
      grep -q '^Authority=Developer ID Application:' "$TMP/signature.txt" || fail "Developer ID Application signature required"
    else
      grep -Eq '^Authority=(Apple Distribution|3rd Party Mac Developer Application):' "$TMP/signature.txt" || fail "App Store distribution signature required"
    fi
    codesign -v -R="anchor apple generic and certificate leaf[subject.OU] = \"$EXPECTED_TEAM\"" "$APP"
  fi
  python3 - "$TMP/entitlements.plist" "$TEMPLATE" "$EDITION" "$TEAM" "$EXPECTED" <<'PY2' || fail "Wrong application group or unexpected entitlements"
import plistlib,sys
actual,template,edition,team,bundle=sys.argv[1:]
expected=plistlib.load(open(template,"rb"))
if team:
    if edition=="appstore":
        expected["com.apple.application-identifier"]=team+"."+bundle
        expected["com.apple.developer.team-identifier"]=team
    else:
        expected["com.apple.security.application-groups"]=[team+".dev.fnsh.notchako"]
# Serialize to compare types as well as values; e.g. integer 1 is not a boolean.
if plistlib.dumps(plistlib.load(open(actual,"rb"))) != plistlib.dumps(expected):
    sys.exit("Signed entitlements do not match the exact edition policy")
PY2
  for SECTION in __info_plist __notch_edition __notch_build; do
    otool -arch "$ARCH" -s __TEXT "$SECTION" "$BIN" > "$TMP/$SECTION.txt" || fail "Cannot inspect $SECTION"
  done
  python3 - "$TMP" "$INFO" "$EDITION" "$MODE" <<'PY2' || fail "Embedded Info.plist or build marker check failed"
import pathlib,plistlib,re,sys
root=pathlib.Path(sys.argv[1])
def section(name):
    rows=(root/(name+".txt")).read_text().splitlines()
    words=[word for line in rows if re.match(r"^[0-9a-fA-F]{8,16}\s",line) for word in line.split()[1:]]
    data=b"".join(bytes.fromhex(w)[::-1] if len(w)==8 else bytes.fromhex(w) for w in words)
    if not data: sys.exit("Missing section "+name)
    return data.rstrip(b"\0")
embedded=plistlib.loads(section("__info_plist"))
bundle=plistlib.load(open(sys.argv[2],"rb"))
if plistlib.dumps(embedded)!=plistlib.dumps(bundle): sys.exit("Embedded plist differs from bundle")
if not all(isinstance(bundle.get(k),str) and bundle[k] for k in ("CFBundleVersion","CFBundleShortVersionString")):
    sys.exit("Missing build identity")
if section("__notch_edition").strip()!=sys.argv[3].encode(): sys.exit("Wrong compiled edition marker")
if section("__notch_build").strip()!=sys.argv[4].encode(): sys.exit("Wrong compiled configuration marker")
PY2
done
# This app has one executable and no nested frameworks/helpers. Reject unexpected
# symlinks or Mach-O files; all scanner failures are fatal, not a clean result.
(cd "$APP" && find . -print) > "$TMP/files.txt"
find "$APP" -type l -print > "$TMP/links.txt"
[[ ! -s "$TMP/links.txt" ]] || fail "Unexpected symlink in bundle"
find "$APP" -type f -print0 > "$TMP/filepaths"
: > "$TMP/symbols.txt"; : > "$TMP/strings.txt"; : > "$TMP/libraries.txt"
found=0
while IFS= read -r -d '' FILE; do
  DESCRIPTION="$(file -b "$FILE")" || fail "Cannot classify bundle file"
  if [[ "$DESCRIPTION" == *Mach-O* ]]; then
    [[ "$FILE" == "$BIN" ]] || fail "Unexpected nested Mach-O"
    found=1
    for ARCH in $ARCHS; do
      otool -arch "$ARCH" -L "$FILE" >> "$TMP/libraries.txt" || fail "Cannot inspect linked libraries"
      nm -arch "$ARCH" "$FILE" >> "$TMP/symbols.txt" || fail "Cannot inspect symbols"
    done
    strings -a "$FILE" >> "$TMP/strings.txt" || fail "Cannot inspect executable strings"
  fi
done < "$TMP/filepaths"
(( found )) || fail "Main executable is not Mach-O"
# All editions carry the reviewed manifest. Compare semantic plist values, not
# only the presence of reason codes; required-reason coverage is also scanned below.
cmp -s "$APP/Contents/Resources/PrivacyInfo.xcprivacy" "$PRIVACY" || fail "Privacy manifest is not the reviewed edition file"
python3 - "$APP/Contents/Resources/PrivacyInfo.xcprivacy" "$PRIVACY" <<'PY2' || fail "Privacy manifest does not match the reviewed edition manifest"
import plistlib,sys
if plistlib.dumps(plistlib.load(open(sys.argv[1],"rb"))) != plistlib.dumps(plistlib.load(open(sys.argv[2],"rb"))):
    sys.exit("Manifest mismatch")
PY2

no_files() {  # pattern, message
  if grep -Ei "$1" "$TMP/files.txt"; then fail "$2"; fi
}
no_links() {  # framework..., message last
  local message="${*: -1}" framework
  for framework in "${@:1:$#-1}"; do
    if grep -q "/$framework.framework/" "$TMP/libraries.txt"; then fail "$message: $framework"; fi
  done
}
no_tap() {
  if grep -E 'AudioHardwareCreateProcessTap|CATapDescription' "$TMP/symbols.txt" "$TMP/strings.txt"; then
    fail "System audio tap referenced in an extension host"
  fi
}
MODELS='\.mlmodel|\.mlpackage|\.onnx'
RESTRICTED='NotchWho|MobileFaceNet|MiniFASNet|AdapterNowPlaying|MediaRemoteAdapter|MRMediaRemote|/PrivateFrameworks/MediaRemote'

case "$EDITION" in
  appstore)
    no_files "notchwho|$MODELS|mediaremote" "Restricted resource present in App Store bundle"
    if grep -Ei "$RESTRICTED" "$TMP/symbols.txt" "$TMP/strings.txt"; then
      fail "Restricted module or model present in App Store executable"
    fi
    no_links Vision CoreML LocalAuthentication MediaRemote "Restricted framework linked in App Store executable"
    # The shipped App Store app contains no extension code at all.
    if grep -E 'NotchakoExtensionKit|NotchakoExtensionRuntime|NotchWhoContract|BrowserLiveAudioContract|ExtensionHost|ExtensionActivity' "$TMP/symbols.txt" "$TMP/strings.txt"; then
      fail "Extension host or SDK code present in App Store executable"
    fi
    ;;
  appstore-companions)
    # The SDK adds uses of required-reason APIs that the shipped manifest does
    # not describe, so this variant must carry its own manifest.
    no_files "notchwho|$MODELS|mediaremote" "Restricted resource present in App Store bundle"
    if grep -Ei "$RESTRICTED" "$TMP/symbols.txt" "$TMP/strings.txt"; then
      fail "Restricted module or model present in App Store executable"
    fi
    no_links MediaRemote "Private framework linked in App Store executable"
    no_links Vision CoreML LocalAuthentication "Restricted framework linked in App Store executable"
    no_tap
    # Now playing from a companion comes from MediaRemote, so only Direct may use it.
    if grep -E 'CompanionNowPlaying' "$TMP/symbols.txt" "$TMP/strings.txt"; then
      fail "Now playing from a companion in an App Store executable"
    fi
    ;;
  direct)
    no_files "mediaremote" "MediaRemote adapter resource in Direct bundle"
    if grep -Ei 'AdapterNowPlaying|MediaRemoteAdapter|MRMediaRemote|/PrivateFrameworks/MediaRemote' "$TMP/symbols.txt" "$TMP/strings.txt"; then
      fail "MediaRemote adapter code in Direct executable"
    fi
    no_files "$MODELS" "Model file in Direct bundle"
    # CryptoKit is allowed: the SDK hashes companion bundle files with it.
    no_links Vision CoreML LocalAuthentication MediaRemote "Restricted framework linked in Direct executable"
    no_tap
    ;;
esac

# App Store builds must declare every required-reason API category their code
# uses, with a reason. Only the categories that can be told from imported
# symbols and selector names are checked here; the reasons are reviewed by hand.
if [[ "$EDITION" != "direct" ]]; then
  [[ -f "$APP/Contents/Resources/PrivacyInfo.xcprivacy" ]] || fail "Privacy manifest is missing"
  python3 - "$APP/Contents/Resources/PrivacyInfo.xcprivacy" "$TMP/symbols.txt" "$TMP/strings.txt" <<'PY' || fail "Privacy manifest does not cover the APIs in use"
import plistlib, re, sys
manifest, symbols, strings = sys.argv[1:]
declared = {}
for entry in plistlib.load(open(manifest, "rb")).get("NSPrivacyAccessedAPITypes", []):
    declared[entry.get("NSPrivacyAccessedAPIType")] = entry.get("NSPrivacyAccessedAPITypeReasons", [])
imported = set()
for line in open(symbols, errors="replace"):
    parts = line.split()
    if len(parts) >= 2 and parts[-2] == "U":
        # x86_64 imports some file calls with a suffix, such as _stat$INODE64.
        imported.add(re.sub(r"\$INODE64$", "", parts[-1]))
selectors = {line.strip() for line in open(strings, errors="replace")}
evidence = {
    "NSPrivacyAccessedAPICategorySystemBootTime": ({"_mach_absolute_time"}, {"systemUptime"}),
    "NSPrivacyAccessedAPICategoryFileTimestamp": (
        {"_stat", "_lstat", "_fstat", "_fstatat", "_getattrlist", "_fgetattrlist", "_getattrlistat",
         "_getattrlistbulk", "_NSFileCreationDate", "_NSFileModificationDate",
         "_NSURLContentModificationDateKey", "_NSURLCreationDateKey"}, set()),
    "NSPrivacyAccessedAPICategoryDiskSpace": (
        {"_statfs", "_statvfs", "_fstatfs", "_fstatvfs", "_NSFileSystemFreeSize", "_NSFileSystemSize",
         "_NSURLVolumeAvailableCapacityKey", "_NSURLVolumeAvailableCapacityForImportantUsageKey",
         "_NSURLVolumeAvailableCapacityForOpportunisticUsageKey", "_NSURLVolumeTotalCapacityKey"}, set()),
    "NSPrivacyAccessedAPICategoryUserDefaults": ({"_OBJC_CLASS_$_NSUserDefaults"}, set()),
}
missing = []
for category, (names, methods) in evidence.items():
    found = sorted((imported & names) | (selectors & methods))
    if found and not declared.get(category):
        missing.append(f"{category} (used through {', '.join(found)})")
if missing:
    sys.exit("Undeclared required-reason APIs: " + "; ".join(missing))
PY
fi

echo "Verified $EDITION ($MODE) identity, signature, metadata and distribution isolation; not notarization or App Review."
