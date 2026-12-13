#!/bin/bash
# Called by the shared Xcode schemes. Compilation only; packaging stays explicit.
# NOTCHAKO_BUILD_ROOT moves the build folder (default: build/ in this repository).
set -euo pipefail
cd "$(dirname "$0")/.."
EDITION="${1:?Missing edition}"
CONFIG="${2:?Missing configuration}"
# The App Store variant with companions is the appstore edition plus one switch.
case "$EDITION" in
  appstore|direct) PACKAGE_EDITION="$EDITION"; COMPANIONS="" ;;
  appstore-companions) PACKAGE_EDITION=appstore; COMPANIONS=1 ;;
  *) exit 2 ;;
esac
case "$CONFIG" in Debug*) MODE=debug ;; Release*) MODE=release ;; *) exit 2 ;; esac
exec env NOTCHAKO_EDITION="$PACKAGE_EDITION" NOTCHAKO_APPSTORE_COMPANIONS="$COMPANIONS" \
  swift build -c "$MODE" --product Notchako \
  --scratch-path "${NOTCHAKO_BUILD_ROOT:-$PWD/build}/Xcode/$EDITION"
