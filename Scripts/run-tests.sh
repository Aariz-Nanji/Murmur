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

# `MURMUR_FORCE_HARNESS=1` runs the bundled harness even when Xcode is available.
#
# Worth having, because once Xcode is installed the fallback path stops being exercised and
# quietly rots — and it is the only thing that works on a machine without Xcode. Running both
# occasionally is also how a divergence between them gets caught: real XCTest's XCTUnwrap records
# a failure as well as throwing, and the bundled one originally did not, which meant the same
# test could pass under one runner and fail under the other.
if [[ "${MURMUR_FORCE_HARNESS:-0}" != "1" ]] \
   && xcrun --find xctest >/dev/null 2>&1 \
   && "$SWIFT" package describe >/dev/null 2>&1; then
  echo "==> Running tests with SwiftPM"
  exec "$SWIFT" test
fi

if [[ "${MURMUR_FORCE_HARNESS:-0}" == "1" ]]; then
  echo "==> MURMUR_FORCE_HARNESS=1; using the bundled harness"
else
  echo "==> XCTest.framework unavailable; using the bundled harness"
fi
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
  Sources/MurmurKit/Transcription/Transcriber.swift
  Sources/MurmurKit/Audio/AudioFormat.swift
  Sources/MurmurKit/Audio/AudioLevelMeter.swift
  Sources/MurmurKit/Audio/SampleAccumulator.swift
)

# Whole directories, added wholesale rather than file by file.
#
# Everything under Capture/ and Sync/ is deliberately dependency-free — Foundation only, no
# AVFoundation, no FluidAudio, no model — precisely so it can be tested here. Globbing them means
# adding a new type does not also mean remembering to edit this list, and forgetting to edit it
# would look like the tests passing rather than like a file that never compiled.
#
# Files elsewhere in MurmurKit stay listed explicitly: ParakeetTranscriber pulls in FluidAudio and
# ModelManager wants a model on disk, neither of which belongs in a suite that must run with no
# network and no permissions.
for directory in Sources/MurmurKit/Capture Sources/MurmurKit/Sync; do
  [[ -d "$directory" ]] || continue
  while IFS= read -r found; do
    SOURCES+=("$found")
  done < <(find "$directory" -name '*.swift' | sort)
done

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

# Generate the test registry.
#
# Discovery used to go through the Objective-C runtime, the way real XCTest does. That broke the
# moment the suite gained `async` tests: `perform(selector)` is a synchronous message send, an
# `async` method is not exposed as a plain selector, and so async tests were skipped *silently* —
# the run reported success having never called them. Emitting explicit calls means every test in
# the file is invoked or the build fails, which is the failure mode we want.
#
# The generator reads the copies in "$OUT/tests" rather than the originals, so it sees exactly
# what gets compiled.
REGISTRY="$OUT/tests/GeneratedRegistry.swift"
{
  echo "// GENERATED by Scripts/run-tests.sh — do not edit."
  echo "func makeRegisteredTests() -> [RegisteredTest] {"
  echo "    ["
  awk '
    # Track the suite currently being read. Matches "final class X: XCTestCase" and friends.
    /^[[:space:]]*(public |internal |private |fileprivate )?(final )?class [A-Za-z0-9_]+[[:space:]]*:[[:space:]]*XCTestCase/ {
      match($0, /class [A-Za-z0-9_]+/)
      suite = substr($0, RSTART + 6, RLENGTH - 6)
      next
    }
    # Zero-argument methods named test*. Helper methods (`private func produce()`) do not match,
    # and neither do setUp/tearDown overrides.
    /^[[:space:]]*func test[A-Za-z0-9_]*\(\)/ {
      if (suite == "") next
      match($0, /func test[A-Za-z0-9_]*/)
      name = substr($0, RSTART + 5, RLENGTH - 5)

      # Emit the exact effect modifiers the method declares, so a sync test does not get a
      # pointless `try await` and the resulting warning.
      prefix = ""
      if ($0 ~ /throws/) prefix = "try "
      if ($0 ~ /\)[[:space:]]*(async|async throws)/) prefix = prefix "await "

      printf "        RegisteredTest(suite: \"%s\", name: \"%s\", run: { let instance = %s(); await runTestCase(instance) { %sinstance.%s() } }),\n", suite, name, suite, prefix, name
    }
  ' "$OUT/tests"/*.swift
  echo "    ]"
  echo "}"
} > "$REGISTRY"

DISCOVERED=$(grep -c "RegisteredTest(suite:" "$REGISTRY" || true)
echo "==> Generated registry with $DISCOVERED tests"
if [[ "$DISCOVERED" -eq 0 ]]; then
  echo "No tests were discovered. The generator's pattern probably no longer matches the test files." >&2
  exit 1
fi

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
