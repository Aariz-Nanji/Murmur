#!/usr/bin/env bash
#
# Run Murmur's unit tests.
#
# Prefers `swift test` when SwiftPM is usable. Falls back to compiling the tests against the
# small harness in Tests/Harness, which exists because XCTest.framework ships with Xcode rather
# than with the Command Line Tools — see that directory for the details.
#
# Either way the test files themselves are ordinary XCTest and are not modified.

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macos14.0"
OUT="build/tests"

# A swift.org toolchain gives us a working SwiftPM, but `swift test` on macOS still needs
# XCTest.framework, which only Xcode provides. So SwiftPM alone isn't enough here.
SWIFT="swift"
for candidate in /Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin/swift \
                 "$HOME/Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin/swift"; do
  [[ -x "$candidate" ]] && SWIFT="$candidate" && break
done

if xcrun --find xctest >/dev/null 2>&1 && "$SWIFT" package describe >/dev/null 2>&1; then
  echo "==> Running tests with SwiftPM"
  exec "$SWIFT" test
fi

echo "==> XCTest.framework unavailable; using the bundled harness"
# Wipe first: the generated copies below are what actually get compiled, so a stale file left
# from a deleted test would keep running — and keep failing — long after its source was gone.
rm -rf "$OUT"
mkdir -p "$OUT"

# The pure-logic types under test, plus what they depend on. Deliberately not the whole app:
# these tests must run with no permissions, no audio device and no model.
#
# Most of these now live in MurmurKit (the cross-platform target) rather than MurmurCore; the
# harness flattens both into one module anyway, so the split only shows up in these paths and
# in which `@testable import` each test file writes.
SOURCES=(
  Sources/MurmurCore/Input/HotkeyStateMachine.swift
  Sources/MurmurKit/Transcription/TextPostProcessor.swift
  Sources/MurmurKit/Audio/AudioFormat.swift
  Sources/MurmurKit/Audio/AudioLevelMeter.swift
  Sources/MurmurKit/Audio/SampleAccumulator.swift
)

TESTS=(Tests/MurmurTests/*.swift)
HARNESS=(Tests/Harness/XCTest.swift Tests/Harness/main.swift)

# `@testable import MurmurCore` / `MurmurKit` in the test files needs a module of that name to
# exist, so the sources under test are compiled into the same module and the imports are
# neutralised. MurmurKit's own sources carry no `import MurmurKit`, so nothing else to strip.
mkdir -p "$OUT/src"
for file in "${SOURCES[@]}"; do
  cp "$file" "$OUT/src/$(basename "$file")"
done
mkdir -p "$OUT/tests"
for file in "${TESTS[@]}"; do
  sed -E 's/^@testable import Murmur(Core|Kit)$//; s/^import XCTest$/import Foundation/' "$file" > "$OUT/tests/$(basename "$file")"
done

swiftc \
  -sdk "$SDK" \
  -target "$TARGET" \
  -swift-version 6 \
  -O \
  -o "$OUT/MurmurTests" \
  "$OUT/src"/*.swift \
  "$OUT/tests"/*.swift \
  "${HARNESS[@]}"

echo
"$OUT/MurmurTests"
