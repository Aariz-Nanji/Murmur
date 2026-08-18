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

# Prefer a swift.org toolchain if one is installed. The SwiftPM inside the Command Line Tools
# is currently broken (see below), and a downloaded toolchain is self-consistent, so this is
# what actually builds the speech engine.
SWIFT="swift"
for candidate in /Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin/swift \
                 "$HOME/Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin/swift"; do
  if [[ -x "$candidate" ]]; then
    SWIFT="$candidate"
    break
  fi
done

if "$SWIFT" package describe >/dev/null 2>&1; then
  echo "==> Building with SwiftPM ($CONFIG)"
  [[ "$SWIFT" != "swift" ]] && echo "    toolchain: $("$SWIFT" --version | head -1)"
  "$SWIFT" build -c "$CONFIG" --product Murmur
  echo "$ROOT/.build/$CONFIG/Murmur"
  exit 0
fi

echo "==> SwiftPM unavailable; compiling with swiftc ($CONFIG)"
echo "    (no speech engine will be linked — see README)"

OUT="build/$CONFIG"
mkdir -p "$OUT"

# SwiftPM splits the app into three targets: MurmurKit (cross-platform logic), MurmurCore
# (the macOS app) and a thin executable, so that tests can import the libraries and the iPhone
# app can depend on MurmurKit alone. Without SwiftPM there is one module, so `import MurmurKit`
# and `import MurmurCore` have nothing to resolve to. Strip them from generated copies —
# mirroring the tree rather than flattening it, so two files may share a basename.
GEN="$OUT/gen"
rm -rf "$GEN"

sources=()
while IFS= read -r file; do
  generated="$GEN/${file#Sources/}"
  mkdir -p "$(dirname "$generated")"
  sed -E 's/^(@testable )?import Murmur(Core|Kit)$//' "$file" > "$generated"
  sources+=("$generated")
done < <(find Sources -name "*.swift" | sort)

flags=(-sdk "$SDK" -target "$TARGET" -swift-version 6 -module-name Murmur)
if [[ "$CONFIG" == "release" ]]; then
  flags+=(-O -whole-module-optimization)
else
  flags+=(-Onone -g)
fi

swiftc "${flags[@]}" -o "$OUT/Murmur" "${sources[@]}"

echo "$ROOT/$OUT/Murmur"
