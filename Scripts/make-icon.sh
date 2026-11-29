#!/usr/bin/env bash
# The app icon, Icon 4 ("Four Stages"), drawn from code.
#
#   Scripts/make-icon.sh          build/Murmur.icns for the Mac bundle (the Default icon)
#   Scripts/make-icon.sh ios      rewrite the iOS icon sets in ios/MurmurNotes/Assets.xcassets
#   Scripts/make-icon.sh svg DIR  1024 SVG masters of every variant, for design review
#
# The Mac icon is generated at build time, never committed, so the repo stays text-only on that
# side and no asset catalogue (or `actool`, which needs full Xcode) is involved. The iOS sets are
# committed, because Xcode compiles them; rerun `ios` after changing the catalogue or geometry.
#
# One renderer for both: Scripts/icon-art compiled with the catalogue
# (Sources/MurmurKit/AppIcon/AppIconVariant.swift) and the drawing code
# (Sources/MurmurCore/UI/AppIconArtwork.swift), the same two files the Mac app uses at run time.

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

TOOL="build/icon-art"
INPUTS=(Scripts/icon-art/main.swift Sources/MurmurKit/AppIcon/AppIconVariant.swift Sources/MurmurCore/UI/AppIconArtwork.swift)
ICNS="build/Murmur.icns"
ICONSET="build/Murmur.iconset"

newer_than_all() {
  local target="$1"; shift
  [[ -f "$target" ]] || return 1
  for input in "$@"; do [[ "$target" -nt "$input" ]] || return 1; done
}

mkdir -p build
if ! newer_than_all "$TOOL" "${INPUTS[@]}"; then
  echo "==> Compiling icon-art"
  xcrun swiftc -O -module-name IconArt -o "$TOOL" "${INPUTS[@]}"
fi

case "${1:-mac}" in
  mac)
    if newer_than_all "$ICNS" "$TOOL"; then exit 0; fi
    rm -rf "$ICONSET"
    echo "==> Drawing app icon"
    "$TOOL" mac-iconset "$ICONSET"
    # iconutil ships with the Command Line Tools, unlike actool which needs full Xcode.
    iconutil --convert icns --output "$ICNS" "$ICONSET"
    rm -rf "$ICONSET"
    echo "    wrote $ICNS"
    ;;
  ios)
    "$TOOL" ios-assets ios/MurmurNotes/Assets.xcassets
    echo "    wrote ios/MurmurNotes/Assets.xcassets/AppIcon*.appiconset"
    ;;
  svg)
    "$TOOL" svg "${2:?usage: make-icon.sh svg DIR}"
    ;;
  previews)
    "$TOOL" previews "${2:?usage: make-icon.sh previews DIR}"
    ;;
  *)
    echo "usage: Scripts/make-icon.sh [mac|ios|svg DIR|previews DIR]" >&2
    exit 1
    ;;
esac
