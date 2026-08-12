#!/usr/bin/env bash
# Generate build/Murmur.icns from Scripts/make-icon.swift.
# Skips the work if the icon is already newer than its source.

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

ICNS="build/Murmur.icns"
ICONSET="build/Murmur.iconset"

if [[ -f "$ICNS" && "$ICNS" -nt Scripts/make-icon.swift ]]; then
  exit 0
fi

mkdir -p build
rm -rf "$ICONSET"

echo "==> Drawing app icon"
swift Scripts/make-icon.swift "$ICONSET" >/dev/null

# iconutil ships with the Command Line Tools, unlike actool which needs full Xcode.
iconutil --convert icns --output "$ICNS" "$ICONSET"
rm -rf "$ICONSET"
echo "    wrote $ICNS"
