#!/bin/bash
# Read-only inspection of an already-built app. Never signs, uploads, or launches it.
#
#   scripts/verify-distribution.sh appstore|appstore-companions|direct /path/to/App.app
#
#   appstore             the App Store app as shipped: no extension code at all
#   appstore-companions  the App Store variant that talks to companion apps
#   direct               the Direct edition, an extension host
set -euo pipefail
if (( $# != 2 )); then echo "Usage: $0 appstore|appstore-companions|direct /path/to/App.app" >&2; exit 2; fi
EDITION="$1"
case "$EDITION" in
  appstore|appstore-companions) EXPECTED=dev.fnsh.notchako ;;
  direct) EXPECTED=dev.fnsh.notchako.direct ;;
  *) echo "Unknown edition" >&2; exit 2 ;;
esac
[[ -d "$2" ]] || { echo "Missing app: $2" >&2; exit 1; }
APP="$(cd "$2" && pwd)"
cd "$(dirname "$0")/.."
BIN="$APP/Contents/MacOS/Notchako"
[[ -f "$BIN" ]] || { echo "Missing executable: $BIN" >&2; exit 1; }
fail() { echo "$*" >&2; exit 1; }
ACTUAL=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")
[[ "$ACTUAL" == "$EXPECTED" ]] || fail "Wrong bundle identifier"
codesign --verify --deep --strict "$APP"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
codesign -d --verbose=4 --entitlements :- "$APP" > "$TMP/entitlements.plist" 2> "$TMP/signature.txt"
[[ -s "$TMP/entitlements.plist" ]] || echo '<plist version="1.0"><dict/></plist>' > "$TMP/entitlements.plist"
entitled() { /usr/libexec/PlistBuddy -c "Print :$1" "$TMP/entitlements.plist" 2>/dev/null | grep -q '^true$'; }

# Extension hosts capture no audio themselves: a companion asks for that permission.
FORBIDDEN_KEYS=()
if [[ "$EDITION" != "appstore" ]]; then
  FORBIDDEN_KEYS=(NSAudioCaptureUsageDescription)
  if /usr/libexec/PlistBuddy -c 'Print :NSAudioCaptureUsageDescription' "$APP/Contents/Info.plist" >/dev/null 2>&1; then
    fail "NSAudioCaptureUsageDescription in Info.plist of an extension host"
  fi
  if entitled com.apple.security.device.audio-input; then fail "Audio input entitlement in an extension host"; fi
fi

# Extract embedded identity too; verify every universal architecture separately.
for ARCH in $(lipo -archs "$BIN"); do
  otool -arch "$ARCH" -s __TEXT __info_plist "$BIN" > "$TMP/section.txt"
  python3 - "$TMP/section.txt" "$EXPECTED" "$ARCH" "${FORBIDDEN_KEYS[@]+"${FORBIDDEN_KEYS[@]}"}" <<'PY' || fail "Embedded Info.plist check failed"
import pathlib, plistlib, re, sys
rows = pathlib.Path(sys.argv[1]).read_text().splitlines()
words = [word for line in rows if re.match(r'^[0-9a-fA-F]{8,16}\s', line) for word in line.split()[1:]]
# otool formats arm64 as little-endian words and x86_64 as individual bytes.
data = b''.join(bytes.fromhex(word)[::-1] if len(word) == 8 else bytes.fromhex(word) for word in words)
if not data:
    sys.exit(f"{sys.argv[3]} has no embedded Info.plist")
embedded = plistlib.loads(data.rstrip(b'\0'))
if embedded.get('CFBundleIdentifier') != sys.argv[2]:
    sys.exit(f"Embedded plist identity mismatch in {sys.argv[3]}")
for key in sys.argv[4:]:
    if key in embedded:
        sys.exit(f"{key} in the embedded Info.plist of {sys.argv[3]}")
PY
done

# What the bundle holds and links, gathered once from every Mach-O file in it.
(cd "$APP" && find . -print) > "$TMP/files.txt"
: > "$TMP/symbols.txt"; : > "$TMP/strings.txt"; : > "$TMP/libraries.txt"
while IFS= read -r FILE; do
  file -b "$FILE" | grep -q 'Mach-O' || continue
  for ARCH in $(lipo -archs "$FILE" 2>/dev/null); do
    otool -arch "$ARCH" -L "$FILE" >> "$TMP/libraries.txt"
  done
  nm "$FILE" >> "$TMP/symbols.txt" 2>/dev/null || true
  strings -a "$FILE" >> "$TMP/strings.txt"
done < <(find "$APP" -type f)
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
RESTRICTED='NotchWho|MobileFaceNet|MiniFASNet|AdapterNowPlaying|MediaRemoteAdapter'

case "$EDITION" in
  appstore)
    entitled com.apple.security.app-sandbox || fail "App Sandbox is off"
    no_files "notchwho|$MODELS|mediaremote" "Restricted resource present in App Store bundle"
    if grep -Ei "$RESTRICTED" "$TMP/symbols.txt" "$TMP/strings.txt"; then
      fail "Restricted module or model present in App Store executable"
    fi
    # The shipped App Store app contains no extension code at all.
    if grep -E 'NotchakoExtensionKit|NotchakoExtensionRuntime|NotchWhoContract|BrowserLiveAudioContract|ExtensionHost|ExtensionActivity' "$TMP/symbols.txt"; then
      fail "Extension host or SDK code present in App Store executable"
    fi
    ;;
  appstore-companions)
    entitled com.apple.security.app-sandbox || fail "App Sandbox is off"
    # The SDK adds uses of required-reason APIs that the shipped manifest does
    # not describe, so this variant must carry its own manifest.
    cmp -s "$APP/Contents/Resources/PrivacyInfo.xcprivacy" Support/AppStore-Companions/PrivacyInfo.xcprivacy \
      || fail "Privacy manifest is not Support/AppStore-Companions/PrivacyInfo.xcprivacy"
    no_files "notchwho|$MODELS|mediaremote" "Restricted resource present in App Store bundle"
    if grep -Ei "$RESTRICTED" "$TMP/symbols.txt" "$TMP/strings.txt"; then
      fail "Restricted module or model present in App Store executable"
    fi
    no_links Vision CoreML LocalAuthentication "Restricted framework linked in App Store executable"
    no_tap
    # Now playing from a companion comes from MediaRemote, so only Direct may use it.
    if grep -E 'CompanionNowPlaying' "$TMP/symbols.txt" "$TMP/strings.txt"; then
      fail "Now playing from a companion in an App Store executable"
    fi
    ;;
  direct)
    grep -q 'flags=.*runtime' "$TMP/signature.txt" || fail "Hardened Runtime is missing"
    if entitled com.apple.security.get-task-allow; then fail "Debug entitlement in Direct bundle"; fi
    no_files "mediaremote" "MediaRemote adapter resource in Direct bundle"
    if grep -Ei 'AdapterNowPlaying|MediaRemoteAdapter' "$TMP/symbols.txt"; then
      fail "MediaRemote adapter code in Direct executable"
    fi
    no_files "$MODELS" "Model file in Direct bundle"
    # CryptoKit is allowed: the SDK hashes companion bundle files with it.
    no_links Vision CoreML LocalAuthentication "Restricted framework linked in Direct executable"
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

# Extension hosts and companions meet in one app group, "<Team ID>.dev.fnsh.notchako".
# A team-signed extension host needs it; any app group present must be exactly that.
if [[ "$EDITION" != "appstore" ]]; then
  TEAM="$(sed -n 's/^TeamIdentifier=//p' "$TMP/signature.txt")"
  if [[ "$TEAM" == "not set" ]]; then TEAM=""; fi
  python3 - "$TMP/entitlements.plist" "$TEAM" "$EDITION" <<'PY' || fail "Wrong application group"
import plistlib, re, sys
path, team, edition = sys.argv[1:]
groups = plistlib.load(open(path, "rb")).get("com.apple.security.application-groups")
if groups is None:
    if team:
        sys.exit(f"A team-signed {edition} build needs the application group {team}.dev.fnsh.notchako")
    sys.exit(0)
if not (isinstance(groups, list) and len(groups) == 1 and isinstance(groups[0], str)
        and re.fullmatch(r"[A-Z0-9]{10}\.dev\.fnsh\.notchako", groups[0])):
    sys.exit(f"Exactly one application group ending in .dev.fnsh.notchako is allowed, found {groups!r}")
if team and groups[0] != f"{team}.dev.fnsh.notchako":
    sys.exit(f"Application group {groups[0]} does not belong to team {team}")
PY
fi
echo "Verified $EDITION identity, signature, and distribution isolation checks."
