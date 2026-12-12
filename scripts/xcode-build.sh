#!/bin/bash
# Called by the shared Xcode schemes. Compilation only; packaging stays explicit.
set -euo pipefail
cd "$(dirname "$0")/.."
EDITION="${1:?Missing edition}"
CONFIG="${2:?Missing configuration}"
case "$EDITION" in appstore|direct) ;; *) exit 2 ;; esac
case "$CONFIG" in Debug*) MODE=debug ;; Release*) MODE=release ;; *) exit 2 ;; esac
exec env NOTCHAKO_EDITION="$EDITION" swift build -c "$MODE" --product Notchako \
  --scratch-path "$PWD/build/Xcode/$EDITION"
