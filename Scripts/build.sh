#!/usr/bin/env bash
#
# Compile the Murmur executable.
#
# Uses `swift build` when SwiftPM works, and falls back to invoking swiftc directly when it
# doesn't. The fallback exists because the SwiftPM that ships inside the Command Line Tools is
# currently broken — its PackageDescription module declares initialisers that its own dylib
# doesn't export, so *every* package manifest fails to link, including `swift package init`'s.
# See README → "Building without Xcode".
#
# In the fallback path FluidAudio is not linked, so `#if canImport(FluidAudio)` selects the
# test engine and the app runs with everything except real transcription. Install a working
# toolchain to get the speech model.
#
# Usage: Scripts/build.sh [debug|release]   (default: release)

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONFIG="${1:-release}"
SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macos14.0"

if swift package describe >/dev/null 2>&1; then
  echo "==> Building with SwiftPM ($CONFIG)"
  swift build -c "$CONFIG" --product Murmur
  echo "$ROOT/.build/$CONFIG/Murmur"
  exit 0
fi

echo "==> SwiftPM unavailable; compiling with swiftc ($CONFIG)"
echo "    (no speech engine will be linked — see README)"

OUT="build/$CONFIG"
mkdir -p "$OUT"

sources=()
while IFS= read -r file; do sources+=("$file"); done < <(find Sources/MurmurCore -name "*.swift" | sort)

# SwiftPM splits the app into a MurmurCore library plus a thin executable so the tests can
# import the library. Without SwiftPM there is one module, so `import MurmurCore` has nothing
# to resolve to — strip it from the generated copy of the entry point.
mkdir -p "$OUT/entry"
sed 's/^import MurmurCore$//' Sources/Murmur/main.swift > "$OUT/entry/main.swift"
sources+=("$OUT/entry/main.swift")

flags=(-sdk "$SDK" -target "$TARGET" -swift-version 6 -module-name Murmur)
if [[ "$CONFIG" == "release" ]]; then
  flags+=(-O -whole-module-optimization)
else
  flags+=(-Onone -g)
fi

swiftc "${flags[@]}" -o "$OUT/Murmur" "${sources[@]}"

echo "$ROOT/$OUT/Murmur"
