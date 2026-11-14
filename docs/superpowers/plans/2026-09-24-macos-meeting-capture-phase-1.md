# macOS Meeting Capture — Phase 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Record an online class on the Mac — system audio plus microphone, mixed — and have it reach the server with a transcript, with a prompt that notices a call has started and offers to record.

**Architecture:** A new `MeetingRecorder` alongside the existing `AudioRecorder`, which stays untouched for dictation. System audio via `ScreenCaptureKit`, microphone via `AVAudioEngine`, both converted to 16 kHz mono Float32 and summed. Audio is written to disk as it arrives and the outbox entry is created at Stop **before** transcription, so nothing that can fail sits between a finished recording and a durable record of it. Meeting detection is a pure decision function fed by CoreAudio and `NSWorkspace`.

**Tech Stack:** Swift 6, ScreenCaptureKit, AVFoundation, CoreAudio, SwiftUI, XCTest.

## Global Constraints

- **Platform floor:** macOS 14 (already set in `Package.swift`).
- **Audio format:** 16 kHz mono Float32 — `AudioFormat.sampleRate` / `AudioFormat.channelCount` in MurmurKit. Never assume the device's rate; always convert.
- **Dictation must not regress.** `AudioRecorder`, `HotkeyManager`, `TextInjector` and the dictation path are not modified. Dictation's own microphone use must never raise the meeting prompt.
- **Nothing records itself.** Detection may offer; only a click starts a recording.
- **Durability first.** The outbox entry is written before transcription, carrying `needsTranscription` — the same shape the iPhone uses after losing four lectures to the opposite order.
- **Crash-survivable file format.** LPCM, written incrementally. An unfinished AAC/m4a has no `moov` atom and decodes to nothing.
- **No literal colour in a view.** `MurmurPalette` is the only file permitted a hex literal.
- **Both test runners must stay green:** `swift test` and `MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`. Baseline at plan time: **539 tests**.
- `MurmurTests` depends on both `MurmurCore` and `MurmurKit`, so Mac logic is directly testable — do not push logic into MurmurKit merely to reach it.

---

### Task 1: The meeting signal, as a pure decision

**Files:**
- Create: `Sources/MurmurCore/Meetings/MeetingSignal.swift`
- Test: `Tests/MurmurTests/MeetingSignalTests.swift`

**Interfaces:**
- Produces: `MeetingSignal.shouldOffer(microphoneInUse:runningBundleIDs:ourOwnDictationActive:suppressed:) -> Bool`, and `MeetingSignal.knownMeetingApps: Set<String>`.

The decision is separated from the system APIs that feed it so it can be tested without a call in progress. CoreAudio and `NSWorkspace` arrive in Task 2.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import MurmurCore

final class MeetingSignalTests: XCTestCase {

    private let zoom = "us.zoom.xos"

    func testOffersWhenTheMicIsHeldByAMeetingApp() {
        XCTAssertTrue(MeetingSignal.shouldOffer(
            microphoneInUse: true, runningBundleIDs: [zoom],
            ourOwnDictationActive: false, suppressed: []
        ))
    }

    /// The mic alone is not evidence: Voice Memos, GarageBand and this app's own dictation all
    /// hold the input device without a meeting happening.
    func testDoesNotOfferForTheMicAlone() {
        XCTAssertFalse(MeetingSignal.shouldOffer(
            microphoneInUse: true, runningBundleIDs: ["com.apple.VoiceMemos"],
            ourOwnDictationActive: false, suppressed: []
        ))
    }

    /// Teams runs permanently. A running meeting app with an idle microphone is a person who
    /// has not joined anything.
    func testDoesNotOfferForAMeetingAppThatIsMerelyOpen() {
        XCTAssertFalse(MeetingSignal.shouldOffer(
            microphoneInUse: false, runningBundleIDs: ["com.microsoft.teams2"],
            ourOwnDictationActive: false, suppressed: []
        ))
    }

    /// Dictation holds the microphone every time it is used. Prompting then would make the
    /// feature unusable for the thing this app already does well.
    func testOurOwnDictationNeverOffers() {
        XCTAssertFalse(MeetingSignal.shouldOffer(
            microphoneInUse: true, runningBundleIDs: [zoom],
            ourOwnDictationActive: true, suppressed: []
        ))
    }

    func testAnAppTheUserSuppressedNeverOffers() {
        XCTAssertFalse(MeetingSignal.shouldOffer(
            microphoneInUse: true, runningBundleIDs: [zoom],
            ourOwnDictationActive: false, suppressed: [zoom]
        ))
    }

    /// Suppressing one app must not suppress the others.
    func testSuppressionIsPerApp() {
        XCTAssertTrue(MeetingSignal.shouldOffer(
            microphoneInUse: true, runningBundleIDs: [zoom, "com.microsoft.teams2"],
            ourOwnDictationActive: false, suppressed: [zoom]
        ))
    }

    func testTheKnownListCoversZoomTeamsAndTheBrowsers() {
        for id in ["us.zoom.xos", "com.microsoft.teams2",
                   "com.google.Chrome", "com.apple.Safari"] {
            XCTAssertTrue(MeetingSignal.knownMeetingApps.contains(id), id)
        }
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter MeetingSignalTests`
Expected: FAIL — `cannot find 'MeetingSignal' in scope`.

- [ ] **Step 3: Write the implementation**

```swift
import Foundation

/// Decides whether to *offer* to record. Never decides to record.
///
/// Split from the APIs that feed it — CoreAudio and `NSWorkspace` — because a decision that can
/// only be exercised by joining a real call is a decision nobody can test.
///
/// **The microphone is the signal; the app list only removes false positives.** Another process
/// holding the input device is the strongest available evidence that a call is happening *now*,
/// and it is app-agnostic, so a class in a browser tab is caught as readily as one in Zoom. The
/// alternatives were considered and rejected in the design: a running meeting app is no evidence
/// at all (Teams is always running), calendar events cost a permission this app otherwise avoids
/// and are useless to someone who keeps no calendar, and waiting for audio to play misses a
/// class joined muted.
public enum MeetingSignal {

    /// Bundle identifiers that make a held microphone likely to be a meeting.
    ///
    /// Browsers are here because Google Meet has no app. That widens the net — a browser playing
    /// a video while something else holds the mic could qualify — and that is the right trade
    /// when the cost of a false positive is one dismissal and the cost of a false negative is a
    /// lecture.
    public static let knownMeetingApps: Set<String> = [
        "us.zoom.xos",
        "com.microsoft.teams2",
        "com.microsoft.teams",
        "com.cisco.webexmeetingsapp",
        "com.google.Chrome",
        "com.apple.Safari",
        "org.mozilla.firefox",
        "company.thebrowser.Browser",
    ]

    public static func shouldOffer(
        microphoneInUse: Bool,
        runningBundleIDs: Set<String>,
        ourOwnDictationActive: Bool,
        suppressed: Set<String>
    ) -> Bool {
        // Dictation holds the microphone every single time it runs. Checked first because it is
        // the one false positive that would fire daily.
        guard !ourOwnDictationActive else { return false }
        guard microphoneInUse else { return false }

        let candidates = runningBundleIDs
            .intersection(knownMeetingApps)
            .subtracting(suppressed)
        return !candidates.isEmpty
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter MeetingSignalTests`
Expected: PASS, 7 tests.

- [ ] **Step 5: Prove the tests discriminate**

Delete the `ourOwnDictationActive` guard and re-run. Expected: `testOurOwnDictationNeverOffers` fails. Restore it. Then change `.subtracting(suppressed)` to ignore its argument and re-run. Expected: `testAnAppTheUserSuppressedNeverOffers` fails. Restore.

- [ ] **Step 6: Commit**

```bash
git add Sources/MurmurCore/Meetings/MeetingSignal.swift Tests/MurmurTests/MeetingSignalTests.swift
git commit -m "feat(macos): decide when to offer to record, as a pure function"
```

---

### Task 2: Watching for a meeting

**Files:**
- Create: `Sources/MurmurCore/Meetings/MeetingWatcher.swift`
- Test: `Tests/MurmurTests/MeetingWatcherTests.swift`

**Interfaces:**
- Consumes: `MeetingSignal.shouldOffer(…)` from Task 1.
- Produces: `MeetingWatcher(environment:)` where `environment` is a `MeetingEnvironment` protocol with `isMicrophoneInUse() -> Bool` and `runningBundleIDs() -> Set<String>`; `watcher.onOffer: ((String) -> Void)?` carrying the bundle ID that triggered it; `watcher.start()` / `stop()`; `watcher.suppress(_ bundleID: String)`; `watcher.dictationIsActive: Bool`.

The real environment reads `kAudioDevicePropertyDeviceIsRunningSomewhere` and `NSWorkspace.shared.runningApplications`. Tests inject a fake.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import MurmurCore

private final class FakeEnvironment: MeetingEnvironment, @unchecked Sendable {
    var micInUse = false
    var running: Set<String> = []
    func isMicrophoneInUse() -> Bool { micInUse }
    func runningBundleIDs() -> Set<String> { running }
}

@MainActor
final class MeetingWatcherTests: XCTestCase {

    func testOffersOnceWhenACallStarts() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env)
        var offers: [String] = []
        watcher.onOffer = { offers.append($0) }

        env.micInUse = true
        env.running = ["us.zoom.xos"]
        watcher.poll()
        watcher.poll()
        watcher.poll()

        XCTAssertEqual(offers, ["us.zoom.xos"], "a single call must not prompt three times")
    }

    /// Leaving and rejoining is a new meeting. Without this the second class of the day is
    /// never offered.
    func testOffersAgainAfterTheCallEnds() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env)
        var offers: [String] = []
        watcher.onOffer = { offers.append($0) }

        env.micInUse = true; env.running = ["us.zoom.xos"]
        watcher.poll()
        env.micInUse = false
        watcher.poll()
        env.micInUse = true
        watcher.poll()

        XCTAssertEqual(offers.count, 2)
    }

    func testSuppressingAnAppStopsItOffering() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env)
        var offers: [String] = []
        watcher.onOffer = { offers.append($0) }

        watcher.suppress("us.zoom.xos")
        env.micInUse = true; env.running = ["us.zoom.xos"]
        watcher.poll()

        XCTAssertTrue(offers.isEmpty)
    }

    func testDictationNeverOffers() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env)
        var offers: [String] = []
        watcher.onOffer = { offers.append($0) }

        watcher.dictationIsActive = true
        env.micInUse = true; env.running = ["us.zoom.xos"]
        watcher.poll()

        XCTAssertTrue(offers.isEmpty)
    }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter MeetingWatcherTests`
Expected: FAIL — `cannot find 'MeetingWatcher' in scope`.

- [ ] **Step 3: Write the implementation**

```swift
import AVFoundation
import AppKit
import CoreAudio
import Foundation

/// The facts `MeetingWatcher` needs from the system, behind a protocol so the decision can be
/// tested without joining a call.
public protocol MeetingEnvironment: Sendable {
    func isMicrophoneInUse() -> Bool
    func runningBundleIDs() -> Set<String>
}

/// Reads the real system. Untested by construction — everything testable lives above it.
public struct SystemMeetingEnvironment: MeetingEnvironment {

    public init() {}

    /// `kAudioDevicePropertyDeviceIsRunningSomewhere` is true when *any* process on the machine
    /// has the device running — which is exactly the question, and is why this works for a call
    /// in a browser tab that owns no app of its own.
    public func isMicrophoneInUse() -> Bool {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        ) == noErr, deviceID != 0 else { return false }

        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        guard AudioObjectGetPropertyData(
            deviceID, &address, 0, nil, &size, &running
        ) == noErr else { return false }

        return running != 0
    }

    public func runningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }
}

/// Polls for a call starting and offers once per call.
@MainActor
public final class MeetingWatcher {

    private let environment: MeetingEnvironment
    private var timer: Timer?
    private var suppressed: Set<String> = []

    /// True while a call is in progress, so the offer is made on the *edge* rather than every
    /// tick. Without it a 90-minute class prompts every few seconds.
    private var offering = false

    /// Set by the dictation path while it holds the microphone.
    public var dictationIsActive = false

    /// Carries the bundle ID that triggered the offer, so "Never for this app" has something to
    /// name.
    public var onOffer: ((String) -> Void)?

    public init(environment: MeetingEnvironment = SystemMeetingEnvironment()) {
        self.environment = environment
    }

    /// Five seconds: fast enough that the prompt arrives while the user is still settling into a
    /// class, slow enough that two CoreAudio reads and a process list are free.
    public func start(interval: TimeInterval = 5) {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    public func suppress(_ bundleID: String) {
        suppressed.insert(bundleID)
    }

    /// Internal so tests can drive it without waiting on a timer.
    func poll() {
        let micInUse = environment.isMicrophoneInUse()
        let running = environment.runningBundleIDs()

        guard MeetingSignal.shouldOffer(
            microphoneInUse: micInUse,
            runningBundleIDs: running,
            ourOwnDictationActive: dictationIsActive,
            suppressed: suppressed
        ) else {
            // The call ended (or never qualified). Arm for the next one.
            if !micInUse { offering = false }
            return
        }

        guard !offering else { return }
        offering = true

        let trigger = running.intersection(MeetingSignal.knownMeetingApps)
            .subtracting(suppressed)
            .sorted()
            .first
        if let trigger { onOffer?(trigger) }
    }
}
```

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter MeetingWatcherTests`
Expected: PASS, 4 tests.

- [ ] **Step 5: Prove the edge-trigger discriminates**

Delete `guard !offering else { return }` and re-run. Expected: `testOffersOnceWhenACallStarts` fails with 3 offers instead of 1. Restore.

- [ ] **Step 6: Commit**

```bash
git add Sources/MurmurCore/Meetings/MeetingWatcher.swift Tests/MurmurTests/MeetingWatcherTests.swift
git commit -m "feat(macos): notice a call starting, once per call"
```

---

### Task 3: Mixing two sources

**Files:**
- Create: `Sources/MurmurKit/Audio/AudioMix.swift`
- Test: `Tests/MurmurTests/AudioMixTests.swift`

**Interfaces:**
- Produces: `AudioMix.sum(_ a: [Float], _ b: [Float]) -> [Float]`.

In MurmurKit rather than MurmurCore because it is pure arithmetic with no platform surface, and the iPhone may later want it.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import MurmurKit

final class AudioMixTests: XCTestCase {

    func testSumsSampleForSample() {
        XCTAssertEqual(AudioMix.sum([0.1, 0.2], [0.3, 0.4]), [0.4, 0.6], accuracy: 0.0001)
    }

    /// The two sources never produce the same number of samples: ScreenCaptureKit and the
    /// microphone are driven by different clocks and start at different moments. Truncating to
    /// the shorter one would silently discard the tail of a lecture.
    func testKeepsTheLongerSourceInFull() {
        XCTAssertEqual(AudioMix.sum([0.1, 0.2, 0.3], [0.1]), [0.2, 0.2, 0.3], accuracy: 0.0001)
        XCTAssertEqual(AudioMix.sum([0.1], [0.1, 0.2, 0.3]), [0.2, 0.2, 0.3], accuracy: 0.0001)
    }

    /// Two loud sources sum past 1.0 and wrap to a scream. Clamping is quieter and audible;
    /// wrapping is not recoverable.
    func testClampsRatherThanWrapping() {
        XCTAssertEqual(AudioMix.sum([0.9], [0.8]), [1.0], accuracy: 0.0001)
        XCTAssertEqual(AudioMix.sum([-0.9], [-0.8]), [-1.0], accuracy: 0.0001)
    }

    func testEmptyInputsAreHandled() {
        XCTAssertEqual(AudioMix.sum([], []), [])
        XCTAssertEqual(AudioMix.sum([0.5], []), [0.5], accuracy: 0.0001)
    }
}

private func XCTAssertEqual(
    _ a: [Float], _ b: [Float], accuracy: Float,
    file: StaticString = #filePath, line: UInt = #line
) {
    XCTAssertEqual(a.count, b.count, "lengths differ", file: file, line: line)
    for (x, y) in zip(a, b) {
        XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line)
    }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter AudioMixTests`
Expected: FAIL — `cannot find 'AudioMix' in scope`.

- [ ] **Step 3: Write the implementation**

```swift
import Foundation

/// Sums two mono Float32 streams into one.
///
/// Deliberately not a weighted mix. The two sources are a lecturer coming out of the speakers
/// and the user asking a question, and there is no fixed ratio between them worth guessing —
/// system volume and microphone gain both move independently. Summing keeps both audible and
/// leaves loudness to the recogniser, which normalises anyway.
public enum AudioMix {

    public static func sum(_ a: [Float], _ b: [Float]) -> [Float] {
        let n = max(a.count, b.count)
        guard n > 0 else { return [] }

        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let left = i < a.count ? a[i] : 0
            let right = i < b.count ? b[i] : 0
            // Clamp, never wrap. Two loud sources exceed 1.0 regularly, and a wrapped sample is
            // a click that the recogniser hears as a consonant.
            out[i] = max(-1, min(1, left + right))
        }
        return out
    }
}
```

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter AudioMixTests`
Expected: PASS, 4 tests.

- [ ] **Step 5: Prove the clamp discriminates**

Replace the clamped line with `out[i] = left + right` and re-run. Expected: `testClampsRatherThanWrapping` fails. Restore.

- [ ] **Step 6: Commit**

```bash
git add Sources/MurmurKit/Audio/AudioMix.swift Tests/MurmurTests/AudioMixTests.swift
git commit -m "feat: sum two audio sources, clamping rather than wrapping"
```

---

### Task 4: Capturing system audio

**Files:**
- Create: `Sources/MurmurCore/Audio/SystemAudioCapture.swift`
- Modify: `Sources/MurmurCore/Permissions/PermissionsManager.swift`
- Test: `Tests/MurmurTests/SystemAudioCaptureTests.swift`

**Interfaces:**
- Produces: `SystemAudioCapture` with `start() async throws`, `stop() async`, and `onSamples: (([Float]) -> Void)?` delivering 16 kHz mono Float32; `SystemAudioCapture.CaptureError`; `PermissionsManager.screenRecordingGranted: Bool`.

`SCStream` cannot be exercised in a unit test — there is no call to capture and no permission in CI. Tests cover the format conversion, which is where the bugs live; the stream wiring is verified by running the app.

- [ ] **Step 1: Write the failing tests**

```swift
import AVFoundation
import XCTest
@testable import MurmurCore
@testable import MurmurKit

final class SystemAudioCaptureTests: XCTestCase {

    /// ScreenCaptureKit delivers the device's rate — 48 kHz on every Mac tested. Handing that to
    /// a 16 kHz model produces chipmunk audio and a garbage transcript, which is the exact
    /// failure the existing AudioRecorder's comment warns about.
    func testConvertsDeviceRateToSixteenKilohertzMono() throws {
        let source = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let converter = try XCTUnwrap(SystemAudioCapture.makeConverter(from: source))

        XCTAssertEqual(converter.outputFormat.sampleRate, AudioFormat.sampleRate)
        XCTAssertEqual(converter.outputFormat.channelCount,
                       AVAudioChannelCount(AudioFormat.channelCount))
        XCTAssertEqual(converter.outputFormat.commonFormat, .pcmFormatFloat32)
    }

    /// A converter built for the wrong input silently produces nothing. Rebuilding per format
    /// change is cheaper than debugging a silent recording.
    func testAConverterIsBuiltForWhateverFormatArrives() throws {
        for rate in [16_000.0, 44_100.0, 48_000.0, 96_000.0] {
            let source = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            XCTAssertNotNil(SystemAudioCapture.makeConverter(from: source), "\(rate)")
        }
    }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter SystemAudioCaptureTests`
Expected: FAIL — `cannot find 'SystemAudioCapture' in scope`.

- [ ] **Step 3: Write the implementation**

```swift
@preconcurrency import AVFoundation
import Foundation
import MurmurKit
import ScreenCaptureKit

/// Captures what the Mac is playing — the lecturer in a Teams call — as 16 kHz mono Float32.
///
/// ### Why this and not the microphone
/// In an online class the audio arrives through the speakers. A microphone recording of speakers
/// is thin and full of room noise, and with headphones on it captures nothing at all.
///
/// ### What it cannot capture
/// The user's own voice. That goes *out* to Teams and never comes back through the system
/// output, which is why `MeetingRecorder` mixes the microphone in as well.
public final class SystemAudioCapture: NSObject, @unchecked Sendable {

    public enum CaptureError: LocalizedError {
        case permissionDenied
        case noDisplay
        case streamFailed(String)

        public var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "Murmur needs Screen Recording access to hear a meeting. Grant it in System Settings › Privacy & Security › Screen Recording, then try again."
            case .noDisplay:
                return "No display was available to capture audio from."
            case .streamFailed(let detail):
                return "Could not start capturing system audio: \(detail)"
            }
        }
    }

    private var stream: SCStream?
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    /// Delivered as samples arrive, on the stream's own queue.
    public var onSamples: (([Float]) -> Void)?

    /// Built once per source format. Exposed so the conversion — where the bugs are — is testable
    /// without a live stream.
    static func makeConverter(from source: AVAudioFormat) -> AVAudioConverter? {
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioFormat.sampleRate,
            channels: AVAudioChannelCount(AudioFormat.channelCount),
            interleaved: false
        ) else { return nil }
        return AVAudioConverter(from: source, to: target)
    }

    public func start() async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false
            )
        } catch {
            // SCShareableContent is the call that fails when Screen Recording is not granted.
            throw CaptureError.permissionDenied
        }
        guard let display = content.displays.first else { throw CaptureError.noDisplay }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true   // never record our own HUD sounds
        // The smallest legal video capture, because SCStream requires video configuration even
        // when only audio is wanted. One pixel a second is the cheapest way to say "audio only".
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: .global(qos: .userInitiated))
        do {
            try await stream.startCapture()
        } catch {
            throw CaptureError.streamFailed(error.localizedDescription)
        }
        self.stream = stream
    }

    public func stop() async {
        try? await stream?.stopCapture()
        stream = nil
        converter = nil
        sourceFormat = nil
    }
}

extension SystemAudioCapture: SCStreamOutput {

    public func stream(
        _ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {
        guard type == .audio,
              let description = CMSampleBufferGetFormatDescription(buffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)
        else { return }

        var format = AVAudioFormat(streamDescription: asbd)
        guard let incoming = format else { return }

        // Rebuild when the format changes — a headset connecting mid-lecture changes the rate,
        // and a converter built for the old one silently produces nothing.
        if sourceFormat?.sampleRate != incoming.sampleRate
            || sourceFormat?.channelCount != incoming.channelCount {
            converter = Self.makeConverter(from: incoming)
            sourceFormat = incoming
        }
        guard let converter,
              let input = AVAudioPCMBuffer(pcmFormat: incoming, frameCapacity: 8192)
        else { return }

        try? CMSampleBufferCopyPCMDataIntoAudioBufferList(
            buffer, at: 0,
            frameCount: Int32(CMSampleBufferGetNumSamples(buffer)),
            into: input.mutableAudioBufferList
        )
        input.frameLength = AVAudioFrameCount(CMSampleBufferGetNumSamples(buffer))

        let ratio = AudioFormat.sampleRate / incoming.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(
            pcmFormat: converter.outputFormat, frameCapacity: capacity
        ) else { return }

        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, output.frameLength > 0,
              let channel = output.floatChannelData?[0] else { return }

        onSamples?(Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength))))
    }
}
```

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter SystemAudioCaptureTests`
Expected: PASS, 2 tests.

- [ ] **Step 5: Add Screen Recording to the permissions manager**

Read `Sources/MurmurCore/Permissions/PermissionsManager.swift` and follow its existing pattern for Accessibility and Microphone. Add `screenRecordingGranted`, using `CGPreflightScreenCaptureAccess()` to check and `CGRequestScreenCaptureAccess()` to prompt. Do not invent a second relaunch mechanism — reuse the one that exists.

- [ ] **Step 6: Commit**

```bash
git add Sources/MurmurCore/Audio/SystemAudioCapture.swift Sources/MurmurCore/Permissions/PermissionsManager.swift Tests/MurmurTests/SystemAudioCaptureTests.swift
git commit -m "feat(macos): capture system audio as 16 kHz mono"
```

---

### Task 5: Recording a meeting, durably

**Files:**
- Create: `Sources/MurmurCore/Audio/MeetingRecorder.swift`
- Create: `Sources/MurmurCore/Audio/MeetingAudioFile.swift`
- Test: `Tests/MurmurTests/MeetingRecorderTests.swift`

**Interfaces:**
- Consumes: `SystemAudioCapture` (Task 4), `AudioMix.sum` (Task 3).
- Produces: `MeetingRecorder` with `start(captureMicrophone:) async throws`, `stop() async throws -> URL`, `isRecording`, `elapsed`, `level`; `MeetingAudioFile.url(for: UUID) -> URL`.

`AudioRecorder` is **not** modified — it stays as dictation's recorder, in memory and capped at five minutes. A 90-minute meeting cannot be held in memory and must not inherit that cap.

- [ ] **Step 1: Write the failing tests**

```swift
import AVFoundation
import XCTest
@testable import MurmurCore
@testable import MurmurKit

final class MeetingRecorderTests: XCTestCase {

    /// A 92-minute lecture is ~176 MB of 16 kHz Float32. Dictation accumulates in memory because
    /// it is capped at five minutes; a meeting cannot.
    func testWritesToDiskAsItGoesRatherThanAccumulating() throws {
        let url = MeetingAudioFile.url(for: UUID())
        defer { try? FileManager.default.removeItem(at: url) }

        let file = try MeetingAudioFile.open(at: url)
        try file.append([Float](repeating: 0.5, count: 16_000))
        try file.append([Float](repeating: 0.25, count: 16_000))
        file.close()

        let read = try AVAudioFile(forReading: url)
        XCTAssertEqual(read.length, 32_000)
        XCTAssertEqual(read.processingFormat.sampleRate, AudioFormat.sampleRate)
        XCTAssertEqual(read.processingFormat.channelCount, 1)
    }

    /// The whole point of the format. An unfinished .m4a has no moov atom and decodes to
    /// nothing, which is how the iPhone lost four lectures.
    func testAFileIsReadableBeforeItIsClosed() throws {
        let url = MeetingAudioFile.url(for: UUID())
        defer { try? FileManager.default.removeItem(at: url) }

        let file = try MeetingAudioFile.open(at: url)
        try file.append([Float](repeating: 0.5, count: 16_000))
        // Deliberately NOT closed — this is the crash case.

        let read = try AVAudioFile(forReading: url)
        XCTAssertGreaterThan(read.length, 0, "a killed recording must still be readable")
        file.close()
    }

    func testTheExtensionIsCaf() {
        XCTAssertEqual(MeetingAudioFile.url(for: UUID()).pathExtension, "caf")
    }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter MeetingRecorderTests`
Expected: FAIL — `cannot find 'MeetingAudioFile' in scope`.

- [ ] **Step 3: Write `MeetingAudioFile`**

```swift
import AVFoundation
import Foundation
import MurmurKit

/// Where a meeting's audio lives, and how it is written.
///
/// **LPCM in a CAF, written as it arrives.** Measured on 2026-09-22: killing a process recording
/// AAC into an `.m4a` leaves a file that cannot be opened at all, because the `moov` atom is
/// written on close. The same test against LPCM/CAF recovered 7.19 of 8 seconds. CAF was built
/// for this — its spec makes "length unknown, still recording" a first-class state.
///
/// It costs 8× the disk of AAC: ~176 MB for a 92-minute lecture. That is the price of a lecture
/// surviving a crash, and it is worth it.
public struct MeetingAudioFile {

    public static func directory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Murmur/Meetings", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    public static func url(for id: UUID) -> URL {
        directory().appendingPathComponent("\(id.uuidString).caf")
    }

    public static func open(at url: URL) throws -> Writer {
        try Writer(url: url)
    }

    public final class Writer {
        private let file: AVAudioFile
        private let format: AVAudioFormat

        init(url: URL) throws {
            guard let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: AudioFormat.sampleRate,
                channels: AVAudioChannelCount(AudioFormat.channelCount),
                interleaved: false
            ) else { throw CocoaError(.fileWriteUnknown) }
            self.format = format
            self.file = try AVAudioFile(
                forWriting: url,
                settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: AudioFormat.sampleRate,
                    AVNumberOfChannelsKey: AudioFormat.channelCount,
                    AVLinearPCMBitDepthKey: 32,
                    AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsNonInterleaved: true,
                ],
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        }

        public func append(_ samples: [Float]) throws {
            guard !samples.isEmpty,
                  let buffer = AVAudioPCMBuffer(
                      pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)
                  ), let channel = buffer.floatChannelData?[0]
            else { return }
            samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            try file.write(from: buffer)
        }

        public func close() {}   // AVAudioFile finalises on deinit
    }
}
```

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter MeetingRecorderTests`
Expected: PASS, 3 tests.

- [ ] **Step 5: Write `MeetingRecorder`**

Wire `SystemAudioCapture` and an `AVAudioEngine` microphone tap into one `MeetingAudioFile.Writer`, summing with `AudioMix.sum`. Reuse `AudioRecorder`'s converter approach for the microphone — read it and follow it rather than inventing a second one. `captureMicrophone: Bool` comes from the setting; when false, only system audio is written. Expose `level` for the HUD.

- [ ] **Step 6: Commit**

```bash
git add Sources/MurmurCore/Audio/MeetingAudioFile.swift Sources/MurmurCore/Audio/MeetingRecorder.swift Tests/MurmurTests/MeetingRecorderTests.swift
git commit -m "feat(macos): record a meeting to disk, survivable from the first second"
```

---

### Task 6: The prompt

**Files:**
- Create: `Sources/MurmurCore/UI/MeetingPromptView.swift`
- Modify: `Sources/MurmurCore/UI/MenuBarView.swift`
- Modify: `Sources/MurmurCore/Core/AppState.swift`
- Test: `Tests/MurmurTests/MeetingPromptTests.swift`

**Interfaces:**
- Consumes: `MeetingWatcher` (Task 2), `MeetingRecorder` (Task 5).
- Produces: `MeetingPromptText.title(for bundleID: String) -> String`, `MeetingPromptText.neverButton(for bundleID: String) -> String`; `AppState.meetingPrompt: String?`.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import MurmurCore

final class MeetingPromptTests: XCTestCase {

    func testNamesTheAppSoTheOfferIsRecognisable() {
        XCTAssertEqual(MeetingPromptText.title(for: "us.zoom.xos"), "Zoom meeting started")
        XCTAssertEqual(MeetingPromptText.title(for: "com.microsoft.teams2"), "Teams meeting started")
    }

    func testAnUnknownAppStillGetsAnHonestTitle() {
        XCTAssertEqual(MeetingPromptText.title(for: "com.example.thing"), "Meeting started")
    }

    /// "Never for this app" must name the app, or the user cannot tell what they are turning off.
    func testTheNeverButtonNamesTheApp() {
        XCTAssertEqual(MeetingPromptText.neverButton(for: "us.zoom.xos"), "Never for Zoom")
    }

    /// The offer must not imply anything is being captured. Nothing is, until the click.
    func testNoWordingSuggestsRecordingHasBegun() {
        for id in ["us.zoom.xos", "com.microsoft.teams2", "com.example.thing"] {
            let title = MeetingPromptText.title(for: id).lowercased()
            XCTAssertFalse(title.contains("recording"), id)
            XCTAssertFalse(title.contains("capturing"), id)
        }
    }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter MeetingPromptTests`
Expected: FAIL — `cannot find 'MeetingPromptText' in scope`.

- [ ] **Step 3: Write the implementation**

```swift
import Foundation

/// The words on the offer.
///
/// Separated from the view because the wording carries a promise — that nothing has been
/// captured yet — and a promise is worth a test.
public enum MeetingPromptText {

    private static let names: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Teams",
        "com.microsoft.teams": "Teams",
        "com.cisco.webexmeetingsapp": "Webex",
        "com.google.Chrome": "Chrome",
        "com.apple.Safari": "Safari",
        "org.mozilla.firefox": "Firefox",
        "company.thebrowser.Browser": "Arc",
    ]

    public static func title(for bundleID: String) -> String {
        if let name = names[bundleID] { return "\(name) meeting started" }
        return "Meeting started"
    }

    public static func neverButton(for bundleID: String) -> String {
        if let name = names[bundleID] { return "Never for \(name)" }
        return "Never for this app"
    }

    /// Says what will happen, not what has happened.
    public static let body = "Record it and write up notes?"
    public static let record = "Record"
    public static let notNow = "Not now"
}
```

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter MeetingPromptTests`
Expected: PASS, 4 tests.

- [ ] **Step 5: Build the view and wire it**

`MeetingPromptView` reuses the existing floating HUD presentation — read `RecordingHUD.swift` and `WindowPresenter.swift` and follow them. Requirements, each from the spec:

- The panel must be non-activating (`NSPanel` with `.nonactivatingPanel`, `becomesKeyOnlyIfNeeded = true`). The user is in a class; stealing keyboard focus is worse than not having the feature.
- It disappears after **30 seconds** if untouched.
- Three actions: **Record** (starts `MeetingRecorder`), **Not now** (dismiss), **Never for …** (calls `watcher.suppress(bundleID)` and dismisses).
- `AppState` holds `meetingPrompt: String?` and sets `watcher.dictationIsActive` around the dictation path so dictation never triggers it.

- [ ] **Step 6: Commit**

```bash
git add Sources/MurmurCore/UI/MeetingPromptView.swift Sources/MurmurCore/UI/MenuBarView.swift Sources/MurmurCore/Core/AppState.swift Tests/MurmurTests/MeetingPromptTests.swift
git commit -m "feat(macos): offer to record when a meeting starts"
```

---

### Task 7: Reaching the server

**Files:**
- Modify: `Sources/MurmurCore/Core/AppState.swift`
- Create: `Sources/MurmurCore/Sync/MeetingSync.swift`
- Test: `Tests/MurmurTests/MeetingSyncTests.swift`

**Interfaces:**
- Consumes: `MeetingRecorder` (Task 5), and from MurmurKit: `SyncQueue`, `CapturePayload`, `CaptureFinisher`.
- Produces: `MeetingSync.finish(recording:startedAt:duration:) async throws`.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurCore
@testable import MurmurKit

final class MeetingSyncTests: XCTestCase {

    /// The bug that cost four lectures on the phone, asserted on the Mac before it can happen:
    /// the outbox entry must exist even when transcription throws.
    func testAFailedTranscriptionStillLeavesARecoverableEntry() async throws {
        let queue = try SyncQueue(directory: temporaryDirectory())
        let sync = MeetingSync(queue: queue, transcribe: { _ in
            throw TranscriptionError.engineFailed("model not downloaded")
        })

        _ = try? await sync.finish(
            recording: URL(fileURLWithPath: "/tmp/does-not-matter.caf"),
            startedAt: Date(), duration: 600
        )

        let pending = await queue.pending()
        XCTAssertEqual(pending.count, 1, "the meeting must still be in the outbox")
        XCTAssertTrue(pending[0].needsTranscription)
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter MeetingSyncTests`
Expected: FAIL — `cannot find 'MeetingSync' in scope`.

- [ ] **Step 3: Write the implementation**

Mirror `CaptureFinisher` on iOS: write the outbox entry with `needsTranscription: true` **first**, then transcribe, then attach the transcript. Read `Sources/MurmurKit/Capture/CaptureFinisher.swift` and reuse it if the shape fits rather than writing a second one — a second implementation of this ordering is a second place for the bug to return.

Set `source: .macos` on the payload. `type` is `.meeting`.

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter MeetingSyncTests`
Expected: PASS.

- [ ] **Step 5: Prove it discriminates**

Move the enqueue after the transcribe call and re-run. Expected: the test fails with 0 pending entries. Restore.

- [ ] **Step 6: Full verification and commit**

```bash
swift build
swift test
MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
git add Sources/MurmurCore/Sync/MeetingSync.swift Sources/MurmurCore/Core/AppState.swift Tests/MurmurTests/MeetingSyncTests.swift
git commit -m "feat(macos): a meeting is durable before it is transcribed"
```

Both runners must be green and above the 539 baseline.

---

## Manual verification

These cannot be unit-tested and must be done on a real Mac before Phase 1 is called done:

1. **Join a Teams or Zoom call.** The prompt appears within ~5 seconds, does not steal focus, and names the app.
2. **Dismiss it and confirm nothing was recorded.**
3. **Use dictation.** No prompt appears.
4. **Record a call, speak during it.** Both the other party and your own voice appear in the transcript.
5. **Kill the app mid-recording** (`kill -9`). The partial file is still readable and is adopted.
6. **Confirm it reaches the phone** — the meeting appears in the library with a transcript.
