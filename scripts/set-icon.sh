#!/bin/bash
# Renders one of the icon designs into Support/AppIcon.icns, then run ./build.sh.
#   scripts/set-icon.sh <design>   (ids are listed at the top of scripts/make-icon.swift)
set -euo pipefail
cd "$(dirname "$0")/.."

DESIGN="${1:?usage: scripts/set-icon.sh wave-text|bubble|cursor|orb|hanzi|keycap|glass|caret|quote|monogram}"
WORK="${TMPDIR:-/tmp}/voiceinput-icon"
rm -rf "$WORK" && mkdir -p "$WORK"

swiftc -O -target arm64-apple-macos26.0 \
    -module-cache-path "${TMPDIR:-/tmp}/voiceinput-module-cache" \
    scripts/make-icon.swift -o "$WORK/make-icon"
"$WORK/make-icon" "$DESIGN" "$WORK/AppIcon.iconset"
iconutil -c icns "$WORK/AppIcon.iconset" -o Support/AppIcon.icns

echo "Support/AppIcon.icns ← $DESIGN"
