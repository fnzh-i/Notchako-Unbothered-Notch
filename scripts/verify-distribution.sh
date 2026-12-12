#!/bin/bash
# Read-only inspection of an already-built app. Never signs, uploads, or launches it.
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# != 2 )); then echo "Usage: $0 appstore|direct /path/to/App.app" >&2; exit 2; fi
EDITION="$1"
APP="$2"
BIN="$APP/Contents/MacOS/Notchako"
[[ -f "$BIN" ]] || { echo "Missing executable: $BIN" >&2; exit 1; }
case "$EDITION" in
  appstore) EXPECTED=dev.fnsh.notchako ;;
  direct) EXPECTED=dev.fnsh.notchako.direct ;;
  *) echo "Unknown edition" >&2; exit 2 ;;
esac
ACTUAL=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")
[[ "$ACTUAL" == "$EXPECTED" ]] || { echo "Wrong bundle identifier" >&2; exit 1; }
codesign --verify --deep --strict "$APP"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
codesign -d --verbose=4 --entitlements :- "$APP" > "$TMP/entitlements.plist" 2> "$TMP/signature.txt"
# Extract embedded identity too; verify every universal architecture separately.
for ARCH in $(lipo -archs "$BIN"); do
  otool -arch "$ARCH" -s __TEXT __info_plist "$BIN" > "$TMP/section.txt"
  python3 - "$TMP/section.txt" "$EXPECTED" <<'PY'
import pathlib, plistlib, re, sys
rows = pathlib.Path(sys.argv[1]).read_text().splitlines()
words = [word for line in rows if re.match(r'^[0-9a-fA-F]{8,16}\s', line) for word in line.split()[1:]]
# otool formats arm64 as little-endian words and x86_64 as individual bytes.
data = b''.join(bytes.fromhex(word)[::-1] if len(word) == 8 else bytes.fromhex(word) for word in words)
assert plistlib.loads(data.rstrip(b'\0'))['CFBundleIdentifier'] == sys.argv[2], 'Embedded plist identity mismatch'
PY
done
if [[ "$EDITION" == "appstore" ]]; then
  /usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$TMP/entitlements.plist" | grep -q '^true$'
  if find "$APP" -iname '*notchwho*' -o -iname '*.mlmodel*' -o -iname '*mediaremote*' | grep -q .; then
    echo "Restricted resource present in App Store bundle" >&2; exit 1
  fi
  nm "$BIN" > "$TMP/symbols.txt"
  strings "$BIN" > "$TMP/strings.txt"
  if grep -Ei 'NotchWho|MobileFaceNet|MiniFASNet|AdapterNowPlaying|MediaRemoteAdapter' "$TMP/symbols.txt" "$TMP/strings.txt"; then
    echo "Restricted module or model present in App Store executable" >&2; exit 1
  fi
else
  grep -q 'flags=.*runtime' "$TMP/signature.txt" || { echo "Hardened Runtime is missing" >&2; exit 1; }
  if /usr/libexec/PlistBuddy -c 'Print :com.apple.security.get-task-allow' "$TMP/entitlements.plist" 2>/dev/null | grep -q '^true$'; then
    echo "Debug entitlement in Direct bundle" >&2; exit 1
  fi
fi
echo "Verified $EDITION identity, signature, and distribution isolation checks."
