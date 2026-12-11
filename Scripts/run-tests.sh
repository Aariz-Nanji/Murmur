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
# Everything in MurmurKit, minus a short exclusion list. Deny-list, not allow-list — the
# direction matters.
#
# This used to be an allow-list, and it failed exactly the way allow-lists do: a new source file
# was written, the file was never compiled into the harness, and the symptom was "cannot find X in
# scope" under one runner while `swift test` passed. A file silently missing from the build is the
# same class of failure as a test that silently never runs, which this harness has already been
# bitten by once.
#
# Inverted, the failure mode inverts with it: a new file is compiled by default, and the only way
# to lose one is to name it below on purpose.
EXCLUDED_SOURCES=(
  # Imports FluidAudio, which the harness has no way to link. Its logic is exercised through the
  # `Transcriber` protocol and `StubTranscriber` instead.
  Sources/MurmurKit/Transcription/ParakeetTranscriber.swift
)

# MurmurCore stays an allow-list: much of it is SwiftUI views, FluidAudio or Sparkle (Update/),
# none of which the harness can link. List a MurmurCore file here when a test starts using it.
SOURCES=(
  Sources/MurmurCore/Audio/AudioDownmix.swift
  Sources/MurmurCore/Audio/AudioRecorder.swift
  Sources/MurmurCore/Core/Settings.swift
  Sources/MurmurCore/Drive/DriveSettingsModel.swift
  Sources/MurmurCore/Audio/MeetingAudioFile.swift
  Sources/MurmurCore/Audio/MeetingRecorder.swift
  Sources/MurmurCore/Audio/SystemAudioCapture.swift
  Sources/MurmurCore/Input/HotkeyConfig.swift
  Sources/MurmurCore/Input/HotkeyStateMachine.swift
  Sources/MurmurCore/Meetings/MeetingPromptController.swift
  Sources/MurmurCore/Meetings/MeetingPromptText.swift
  Sources/MurmurCore/Meetings/MeetingSignal.swift
  Sources/MurmurCore/Meetings/MeetingWatcher.swift
  Sources/MurmurCore/Output/TextInjector.swift
  Sources/MurmurCore/Permissions/PermissionRow.swift
  Sources/MurmurCore/Permissions/PermissionsManager.swift
  Sources/MurmurCore/Permissions/SystemSettingsLink.swift
  Sources/MurmurCore/Sync/MacEnrolment.swift
  Sources/MurmurCore/Sync/MeetingSync.swift
  Sources/MurmurCore/Sync/MeetingTranscriptionPipeline.swift
  Sources/MurmurCore/UI/Library/LibraryActivation.swift
  Sources/MurmurCore/UI/Library/LibraryModel.swift
  Sources/MurmurCore/UI/MenuBarIcon.swift
  Sources/MurmurCore/UI/Onboarding/MicrophonePermission.swift
  Sources/MurmurCore/UI/Onboarding/OnboardingFlow.swift
)

while IFS= read -r found; do
  skip=""
  for excluded in "${EXCLUDED_SOURCES[@]}"; do
    [[ "$found" == "$excluded" ]] && skip=1 && break
  done
  [[ -n "$skip" ]] || SOURCES+=("$found")
done < <(find Sources/MurmurKit -name '*.swift' | sort)

# A stale exclusion is silent rot: the named file gets renamed or deleted, the entry stops
# matching anything, and nobody notices until something else breaks. Fail loudly instead.
for excluded in "${EXCLUDED_SOURCES[@]}"; do
  if [[ ! -f "$excluded" ]]; then
    echo "Excluded source '$excluded' no longer exists; update EXCLUDED_SOURCES." >&2
    exit 1
  fi
done

TESTS=(Tests/MurmurTests/*.swift)
HARNESS=(Tests/Harness/XCTest.swift Tests/Harness/main.swift)

# `@testable import MurmurCore` / `MurmurKit` in the test files needs a module of that name to
# exist, so the sources under test are compiled into the same module and the imports are
# neutralised.
#
# The same applies to the sources themselves: a MurmurCore file that says `import MurmurKit` is
# correct under SwiftPM and a hard error here, where both targets are one flat module and no
# module named MurmurKit is ever built. Stripping the line rather than forbidding it keeps the
# two runners compiling the same file — the alternative was for MurmurCore sources in the harness
# to avoid MurmurKit entirely, which quietly rules out shared constants like `AudioFormat`.
mkdir -p "$OUT/src"
for file in "${SOURCES[@]}"; do
  sed -E 's/^import MurmurKit$//' "$file" > "$OUT/src/$(basename "$file")"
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
    # A bare "@MainActor" line immediately before the class decl means every method on it —
    # even a plain synchronous `func test...()` — is actor-isolated, so calling it from the
    # registry (which runs outside that actor) is itself a suspension point and needs `await`,
    # exactly as if the method had been declared `async`.
    /^[[:space:]]*@MainActor[[:space:]]*$/ {
      suiteIsMainActor = 1
      next
    }
    # Track the suite currently being read. Matches "final class X: XCTestCase" and friends.
    /^[[:space:]]*(public |internal |private |fileprivate )?(final )?class [A-Za-z0-9_]+[[:space:]]*:[[:space:]]*XCTestCase/ {
      match($0, /class [A-Za-z0-9_]+/)
      suite = substr($0, RSTART + 6, RLENGTH - 6)
      classIsMainActor = suiteIsMainActor
      suiteIsMainActor = 0
      next
    }
    # A pending "@MainActor" is only meant to describe the very next declaration. Left alone it
    # survives blank lines and other attributes and then attaches itself to the next XCTestCase
    # class the awk pass happens to reach — a helper class or a free function marked
    # `@MainActor` earlier in the file, or even in an earlier file in the glob, would otherwise
    # mislabel an unrelated suite. Clear it on anything that is not blank, not another attribute,
    # and not a comment — a doc comment between the attribute and the class it documents
    # (`@MainActor` / `/// why` / `final class X`) is ordinary Swift and must not drop the flag.
    /^[[:space:]]*$/ { next }
    /^[[:space:]]*@[A-Za-z_]/ { next }
    /^[[:space:]]*(\/\/|\/\*)/ { next }
    # Kept for one line: a "@MainActor" just above a test method makes that method alone
    # actor-isolated, which needs the same treatment as a `@MainActor` suite.
    { methodIsMainActor = suiteIsMainActor; suiteIsMainActor = 0 }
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

      # A `@MainActor` suite needs its instance constructed on the actor too — see
      # `runTestCase(onMainActor:_:)` in XCTest.swift for why the plain form does not typecheck.
      if (classIsMainActor || methodIsMainActor) {
        printf "        RegisteredTest(suite: \"%s\", name: \"%s\", run: { await runTestCase(onMainActor: %s.self) { %s$0.%s() } }),\n", suite, name, suite, prefix, name
      } else {
        printf "        RegisteredTest(suite: \"%s\", name: \"%s\", run: { let instance = %s(); await runTestCase(instance) { %sinstance.%s() } }),\n", suite, name, suite, prefix, name
      }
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

# MURMUR_TEST_HARNESS marks this binary as a test run. `MeetingAudioFile.directory()` refuses to
# resolve the installed app's recordings folder in one, and cannot tell by looking: the harness's
# XCTestCase is not the class real XCTest registers.
swiftc \
  -sdk "$SDK" \
  -target "$TARGET" \
  -swift-version 6 \
  -D MURMUR_TEST_HARNESS \
  -O \
  -o "$OUT/MurmurTests" \
  "$OUT/src"/*.swift \
  "$OUT/tests"/*.swift \
  "${HARNESS[@]}"

echo
"$OUT/MurmurTests"
