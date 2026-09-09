# iPhone Capture App — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An iPhone app that records a lecture, transcribes it on-device, and syncs the transcript to the deployed backend — surviving screen lock, phone calls, and no network.

**Architecture:** Everything that can be pure Swift lives in `MurmurKit`, the existing platform-neutral package, and is tested on macOS through the repo's own harness. The iOS app is a thin shell over that: `AVAudioSession` plumbing and three SwiftUI screens. This split exists for a practical reason as much as an architectural one — **Xcode is not installed yet**, so Tasks 1–7 are executable today and Tasks 8–12 are gated on it.

**Tech Stack:** Swift 6 (strict concurrency) · SwiftUI · AVFoundation · FluidAudio (Parakeet TDT v3) · SwiftPM · the repo's `Scripts/run-tests.sh` harness

## Global Constraints

- Sub-project 3 of `docs/superpowers/specs/2026-08-17-ai-notes-platform-design.md`. Read §4 (iPhone app) before starting.
- **Nothing added to `MurmurKit` may import AppKit, SwiftUI, UIKit, ApplicationServices, IOKit or CoreGraphics.** That restriction is the entire point of the target — it is what lets the iPhone compile against it. `Foundation` is fine; `AVFoundation` is not, in MurmurKit.
- **Never modify `backend/`.** Sub-project 1 is deployed and its tests are green.
- Swift 6 strict concurrency. Types crossing an actor boundary must be `Sendable`.
- Tests run with `./Scripts/run-tests.sh`. They must pass with **no microphone, no model, no network, and no permissions** — every external dependency is injected.
- **A lecture happens once.** Any code on the recording path prefers dumb-and-durable over clever. When in doubt, write to disk.
- **The transcript is sacred.** Sync is idempotent on a client-generated `clientId`; the backend turns a resend into an update. Never generate a fresh `clientId` for a retry.
- The deployed API is `https://murmur-o3nawvgfs-aariz-2230s-projects.vercel.app`. Device keys are `mk_`-prefixed bearer tokens. **Store the key in the iOS Keychain, never in `UserDefaults`.**
- No secret values in logs, test output, or error messages — including partial device keys.

---

### Task 1: The capture payload and its wire format

The JSON contract with the deployed backend. Getting this exactly right is what makes every later task testable, because from here on the sync path can be exercised against a known-good encoding.

**Files:**
- Create: `Sources/MurmurKit/Capture/CapturePayload.swift`
- Test: `Tests/MurmurTests/CapturePayloadTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `CaptureType` — `.lecture | .meeting | .dictation`
  - `CaptureSource` — `.ios | .macos | .web`
  - `TranscriptSegment { text: String, startMs: Int, endMs: Int }`
  - `CaptureBookmark { atMs: Int, label: String? }`
  - `CapturePayload` with `clientId: UUID`, `type`, `title`, `startedAt: Date`, `durationSeconds: Int`, `source`, `transcript: TranscriptPayload`, `bookmarks: [CaptureBookmark]`
  - `CapturePayload.encoder: JSONEncoder` — configured with the exact date strategy the backend accepts

- [ ] **Step 1: Write the failing test**

`Tests/MurmurTests/CapturePayloadTests.swift`:

```swift
import XCTest
@testable import MurmurKit

final class CapturePayloadTests: XCTestCase {

    private func sample() -> CapturePayload {
        CapturePayload(
            clientId: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
            type: .lecture,
            title: "Organic Chemistry — Week 3",
            // 2026-08-18T09:00:00Z. Verify with `date -u -r 1787043600` before changing it —
            // an epoch constant that silently means a different hour turns a correct formatter
            // into a mystery timezone bug.
            startedAt: Date(timeIntervalSince1970: 1_787_043_600),
            durationSeconds: 5400,
            source: .ios,
            transcript: TranscriptPayload(
                fullText: "Today we cover stereochemistry.",
                segments: [TranscriptSegment(text: "Today we cover stereochemistry.", startMs: 0, endMs: 3100)],
                engine: "parakeet-tdt-v3",
                language: "en"
            ),
            bookmarks: [CaptureBookmark(atMs: 120_000, label: "exam hint")]
        )
    }

    private func encodedObject(_ payload: CapturePayload) throws -> [String: Any] {
        let data = try CapturePayload.encoder.encode(payload)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testEncodesEveryFieldTheBackendRequires() throws {
        let json = try encodedObject(sample())
        // The backend rejects the payload outright if any of these is missing or misnamed,
        // and a rejected lecture is a lost lecture.
        for key in ["clientId", "type", "title", "startedAt", "durationSeconds", "source", "transcript"] {
            XCTAssertNotNil(json[key], "missing required key \(key)")
        }
        XCTAssertEqual(json["type"] as? String, "lecture")
        XCTAssertEqual(json["source"] as? String, "ios")
        XCTAssertEqual(json["durationSeconds"] as? Int, 5400)
    }

    func testClientIdIsLowercasedUuidString() throws {
        let json = try encodedObject(sample())
        // The backend column is `uuid`; Postgres accepts either case, but the unique index that
        // makes sync idempotent compares the canonical form. Lowercase everywhere avoids ever
        // finding out whether that matters.
        XCTAssertEqual(json["clientId"] as? String, "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
    }

    func testStartedAtIsIso8601WithMilliseconds() throws {
        let json = try encodedObject(sample())
        XCTAssertEqual(json["startedAt"] as? String, "2026-08-18T09:00:00.000Z")
    }

    func testTranscriptNestsSegmentsWithMillisecondBounds() throws {
        let json = try encodedObject(sample())
        let transcript = try XCTUnwrap(json["transcript"] as? [String: Any])
        XCTAssertEqual(transcript["fullText"] as? String, "Today we cover stereochemistry.")
        XCTAssertEqual(transcript["engine"] as? String, "parakeet-tdt-v3")
        XCTAssertEqual(transcript["language"] as? String, "en")

        let segments = try XCTUnwrap(transcript["segments"] as? [[String: Any]])
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0]["startMs"] as? Int, 0)
        XCTAssertEqual(segments[0]["endMs"] as? Int, 3100)
    }

    func testBookmarksEncodeAndSurviveAMissingLabel() throws {
        var payload = sample()
        payload.bookmarks = [
            CaptureBookmark(atMs: 1000, label: nil),
            CaptureBookmark(atMs: 2000, label: "here"),
        ]
        let marks = try XCTUnwrap(try encodedObject(payload)["bookmarks"] as? [[String: Any]])
        XCTAssertEqual(marks.count, 2)
        XCTAssertEqual(marks[0]["atMs"] as? Int, 1000)
        XCTAssertNil(marks[0]["label"])
        XCTAssertEqual(marks[1]["label"] as? String, "here")
    }

    func testRoundTripsThroughItsOwnDecoder() throws {
        let original = sample()
        let data = try CapturePayload.encoder.encode(original)
        let decoded = try CapturePayload.decoder.decode(CapturePayload.self, from: data)
        // The queue in Task 7 persists payloads to disk and reads them back on relaunch. If this
        // round trip is lossy, a lecture recorded before a crash syncs as something else.
        XCTAssertEqual(decoded, original)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `./Scripts/run-tests.sh`
Expected: FAIL — `CapturePayload` is undefined.

- [ ] **Step 3: Write the payload**

`Sources/MurmurKit/Capture/CapturePayload.swift`:

```swift
import Foundation

/// What kind of thing was recorded. Mirrors the backend's `capture_type` enum exactly — a value
/// outside this set is rejected by Postgres, not merely by validation.
public enum CaptureType: String, Codable, CaseIterable, Sendable {
    case lecture, meeting, dictation
}

/// Which app produced the capture. Mirrors the backend's `capture_source` enum.
public enum CaptureSource: String, Codable, CaseIterable, Sendable {
    case ios, macos, web
}

/// One timed chunk of transcript. Times are milliseconds from the start of the recording, which
/// is what lets the detail screen scrub to a bookmark.
public struct TranscriptSegment: Codable, Equatable, Sendable {
    public let text: String
    public let startMs: Int
    public let endMs: Int

    public init(text: String, startMs: Int, endMs: Int) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
    }
}

/// A moment the user marked while recording.
public struct CaptureBookmark: Codable, Equatable, Sendable {
    public let atMs: Int
    public let label: String?

    public init(atMs: Int, label: String? = nil) {
        self.atMs = atMs
        self.label = label
    }
}

public struct TranscriptPayload: Codable, Equatable, Sendable {
    public let fullText: String
    public let segments: [TranscriptSegment]
    public let engine: String
    public let language: String

    public init(fullText: String, segments: [TranscriptSegment], engine: String, language: String = "en") {
        self.fullText = fullText
        self.segments = segments
        self.engine = engine
        self.language = language
    }
}

/// The body of `POST /api/captures`.
///
/// `clientId` is generated on this device when recording starts and never changes — not on
/// retry, not on re-transcription. It is the identity of the capture as far as the server is
/// concerned, and the unique index behind it is what turns a resend into an update instead of a
/// duplicate lecture in the user's library.
public struct CapturePayload: Codable, Equatable, Sendable {
    public let clientId: UUID
    public let type: CaptureType
    public var title: String
    public let startedAt: Date
    public var durationSeconds: Int
    public let source: CaptureSource
    public var transcript: TranscriptPayload
    public var bookmarks: [CaptureBookmark]

    public init(
        clientId: UUID,
        type: CaptureType,
        title: String,
        startedAt: Date,
        durationSeconds: Int,
        source: CaptureSource = .ios,
        transcript: TranscriptPayload,
        bookmarks: [CaptureBookmark] = []
    ) {
        self.clientId = clientId
        self.type = type
        self.title = title
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.source = source
        self.transcript = transcript
        self.bookmarks = bookmarks
    }

    // MARK: - Coding

    private enum CodingKeys: String, CodingKey {
        case clientId, type, title, startedAt, durationSeconds, source, transcript, bookmarks
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decode(String.self, forKey: .clientId)
        guard let uuid = UUID(uuidString: raw) else {
            throw DecodingError.dataCorruptedError(
                forKey: .clientId, in: container, debugDescription: "not a UUID"
            )
        }
        clientId = uuid
        type = try container.decode(CaptureType.self, forKey: .type)
        title = try container.decode(String.self, forKey: .title)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        durationSeconds = try container.decode(Int.self, forKey: .durationSeconds)
        source = try container.decode(CaptureSource.self, forKey: .source)
        transcript = try container.decode(TranscriptPayload.self, forKey: .transcript)
        bookmarks = try container.decodeIfPresent([CaptureBookmark].self, forKey: .bookmarks) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Lowercased explicitly: Foundation uppercases `UUID.uuidString`, and the canonical form
        // in Postgres is lowercase.
        try container.encode(clientId.uuidString.lowercased(), forKey: .clientId)
        try container.encode(type, forKey: .type)
        try container.encode(title, forKey: .title)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encode(source, forKey: .source)
        try container.encode(transcript, forKey: .transcript)
        try container.encode(bookmarks, forKey: .bookmarks)
    }

    // MARK: - Coders

    /// `Date.ISO8601FormatStyle`, not `ISO8601DateFormatter`.
    ///
    /// The formatter is a class and is not `Sendable`, so holding one in a `static let` is a
    /// hard compile error under Swift 6 strict concurrency — "may have shared mutable state".
    /// The format style is a `Sendable` value type and can be shared safely. Reaching for
    /// `nonisolated(unsafe)` here would silence the compiler by asserting something about
    /// `ISO8601DateFormatter`'s thread-safety that we have not verified.
    ///
    /// Fractional seconds are included because the on-disk queue compares encoded payloads, so a
    /// stable explicit format matters more than what the server happens to tolerate. Parsing also
    /// accepts input *without* fractional seconds, so a timestamp that has round-tripped through
    /// the API still decodes.
    private static let dateStyle = Date.ISO8601FormatStyle(
        includingFractionalSeconds: true,
        timeZone: .gmt
    )

    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(dateStyle))
        }
        return encoder
    }()

    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            guard let date = try? Date(raw, strategy: dateStyle) else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath, debugDescription: "bad ISO 8601 date: \(raw)"
                ))
            }
            return date
        }
        return decoder
    }()
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `./Scripts/run-tests.sh`
Expected: PASS — 6 new tests plus everything already there.

If `run-tests.sh` reports "no such module", the harness compiles a fixed file list; add the new source and test files to it. Do not move the file to make the harness happy.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Capture/ Tests/MurmurTests/CapturePayloadTests.swift Scripts/run-tests.sh
git commit -m "feat(kit): capture payload matching the backend wire format"
```

---

### Task 2: Retry backoff

The schedule the sync queue retries on. Pure arithmetic, so it gets its own task and its own tests rather than hiding inside the queue where the interesting cases would go unexercised.

**Files:**
- Create: `Sources/MurmurKit/Sync/BackoffPolicy.swift`
- Test: `Tests/MurmurTests/BackoffPolicyTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces: `BackoffPolicy` with `delay(forAttempt: Int) -> TimeInterval` and `shouldRetry(after: Int) -> Bool`; `BackoffPolicy.standard`

- [ ] **Step 1: Write the failing test**

`Tests/MurmurTests/BackoffPolicyTests.swift`:

```swift
import XCTest
@testable import MurmurKit

final class BackoffPolicyTests: XCTestCase {

    private let policy = BackoffPolicy(base: 2, multiplier: 2, maximum: 300, maximumAttempts: 10, jitter: 0)

    func testFirstAttemptWaitsTheBaseDelay() {
        XCTAssertEqual(policy.delay(forAttempt: 1), 2, accuracy: 0.001)
    }

    func testDelayGrowsExponentially() {
        XCTAssertEqual(policy.delay(forAttempt: 2), 4, accuracy: 0.001)
        XCTAssertEqual(policy.delay(forAttempt: 3), 8, accuracy: 0.001)
        XCTAssertEqual(policy.delay(forAttempt: 4), 16, accuracy: 0.001)
    }

    func testDelayIsCapped() {
        // Without a ceiling the tenth retry would be over four hours away, which in practice
        // means the lecture never syncs.
        XCTAssertEqual(policy.delay(forAttempt: 20), 300, accuracy: 0.001)
    }

    func testAttemptZeroOrLessIsTreatedAsTheFirst() {
        XCTAssertEqual(policy.delay(forAttempt: 0), 2, accuracy: 0.001)
        XCTAssertEqual(policy.delay(forAttempt: -5), 2, accuracy: 0.001)
    }

    func testStopsRetryingAfterTheLimit() {
        XCTAssertTrue(policy.shouldRetry(after: 9))
        XCTAssertFalse(policy.shouldRetry(after: 10))
        XCTAssertFalse(policy.shouldRetry(after: 11))
    }

    func testJitterStaysWithinItsBand() {
        let jittered = BackoffPolicy(base: 10, multiplier: 1, maximum: 300, maximumAttempts: 10, jitter: 0.5)
        // Jitter exists so that a phone which lost Wi-Fi mid-lecture doesn't retry in lockstep
        // with every other queued capture. The band, not the value, is what's testable.
        for _ in 0..<200 {
            let delay = jittered.delay(forAttempt: 1)
            XCTAssertGreaterThanOrEqual(delay, 5)
            XCTAssertLessThanOrEqual(delay, 15)
        }
    }

    func testJitterNeverPushesADelayPastTheCeiling() {
        // The interesting case is an attempt already at the ceiling: jitter applied afterwards
        // would take it over, making `maximum` a suggestion rather than a bound. Sampled rather
        // than reasoned about, because the failure is probabilistic.
        let policy = BackoffPolicy(base: 10, multiplier: 2, maximum: 100, maximumAttempts: 20, jitter: 0.5)
        for attempt in 1...20 {
            for _ in 0..<50 {
                let delay = policy.delay(forAttempt: attempt)
                XCTAssertLessThanOrEqual(delay, 100)
                XCTAssertGreaterThanOrEqual(delay, 0)
            }
        }
    }

    func testStandardPolicyIsSaneForALecture() {
        let standard = BackoffPolicy.standard
        XCTAssertGreaterThan(standard.maximumAttempts, 5)
        XCTAssertLessThanOrEqual(standard.delay(forAttempt: 1), 10)
        XCTAssertLessThanOrEqual(standard.delay(forAttempt: 99), standard.maximum)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `./Scripts/run-tests.sh`
Expected: FAIL — `BackoffPolicy` is undefined.

- [ ] **Step 3: Write the policy**

`Sources/MurmurKit/Sync/BackoffPolicy.swift`:

```swift
import Foundation

/// How long to wait before retrying a failed sync, and when to stop.
///
/// The shape matters more than the numbers: fast enough that a brief tunnel costs seconds, slow
/// enough that a phone with no signal for an hour isn't burning battery on doomed requests.
public struct BackoffPolicy: Equatable, Sendable {
    /// Delay before the first retry, in seconds.
    public let base: TimeInterval
    /// Growth factor per attempt.
    public let multiplier: Double
    /// Ceiling, so late retries stay reachable rather than receding past usefulness.
    public let maximum: TimeInterval
    /// After this many failures the item is parked for a manual retry rather than looping forever.
    public let maximumAttempts: Int
    /// Random spread, 0...1, applied as a fraction of the computed delay.
    public let jitter: Double

    public init(
        base: TimeInterval,
        multiplier: Double,
        maximum: TimeInterval,
        maximumAttempts: Int,
        jitter: Double
    ) {
        self.base = base
        self.multiplier = multiplier
        self.maximum = maximum
        self.maximumAttempts = maximumAttempts
        self.jitter = jitter
    }

    /// 5 s, doubling, capped at 10 minutes, giving up after 12 tries — roughly an hour of
    /// trying, which covers a flight or a basement lecture hall.
    public static let standard = BackoffPolicy(
        base: 5, multiplier: 2, maximum: 600, maximumAttempts: 12, jitter: 0.2
    )

    public func delay(forAttempt attempt: Int) -> TimeInterval {
        let n = max(1, attempt)
        let raw = base * pow(multiplier, Double(n - 1))
        let capped = min(raw, maximum)
        guard jitter > 0 else { return capped }

        let spread = capped * jitter
        let jittered = capped + Double.random(in: -spread...spread)
        // Clamped *after* jitter, not before. Jittering a value already at the ceiling would
        // otherwise push it above `maximum` — with the standard policy, up to 12 minutes against
        // a stated ceiling of 10 — which makes the field a suggestion rather than a bound.
        return min(maximum, max(0, jittered))
    }

    public func shouldRetry(after failures: Int) -> Bool {
        failures < maximumAttempts
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `./Scripts/run-tests.sh`
Expected: PASS — 8 new tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Sync/BackoffPolicy.swift Tests/MurmurTests/BackoffPolicyTests.swift Scripts/run-tests.sh
git commit -m "feat(kit): exponential backoff policy for sync retries"
```

---

### Task 3: Recording session state machine

The bookkeeping around a recording: elapsed time, bookmarks, and what a phone call does to both. No `AVFoundation` — this is the same pattern as `HotkeyStateMachine`, where the decisions are pure and testable and the OS plumbing is a thin caller.

**Files:**
- Create: `Sources/MurmurKit/Capture/RecordingSession.swift`
- Test: `Tests/MurmurTests/RecordingSessionTests.swift`

**Interfaces:**
- Consumes: `CaptureBookmark` (Task 1).
- Produces:
  - `RecordingSession.State` — `.idle | .recording | .interrupted | .finished`
  - `RecordingSession(clientId:type:startedAt:)`, `start(at:)`, `interrupt(at:)`, `resume(at:)`, `finish(at:)`, `addBookmark(at:label:)`
  - `elapsed(at: TimeInterval) -> TimeInterval` — excludes interrupted time
  - `segmentBoundariesMs: [Int]`, `bookmarks: [CaptureBookmark]`

- [ ] **Step 1: Write the failing test**

`Tests/MurmurTests/RecordingSessionTests.swift`:

```swift
import XCTest
@testable import MurmurKit

final class RecordingSessionTests: XCTestCase {

    private func session() -> RecordingSession {
        RecordingSession(clientId: UUID(), type: .lecture, startedAt: Date(timeIntervalSince1970: 0))
    }

    func testStartsIdleAndBecomesRecording() {
        var s = session()
        XCTAssertEqual(s.state, .idle)
        s.start(at: 0)
        XCTAssertEqual(s.state, .recording)
    }

    func testElapsedTracksTheClockWhileRecording() {
        var s = session()
        s.start(at: 100)
        XCTAssertEqual(s.elapsed(at: 130), 30, accuracy: 0.001)
    }

    func testInterruptionDoesNotAdvanceElapsedTime() {
        var s = session()
        s.start(at: 0)
        s.interrupt(at: 10)      // phone call
        XCTAssertEqual(s.state, .interrupted)
        // A three-minute call must not appear as three minutes of silent lecture, or every
        // bookmark after it points at the wrong moment.
        XCTAssertEqual(s.elapsed(at: 190), 10, accuracy: 0.001)
        s.resume(at: 190)
        XCTAssertEqual(s.state, .recording)
        XCTAssertEqual(s.elapsed(at: 200), 20, accuracy: 0.001)
    }

    func testInterruptionRecordsASegmentBoundary() {
        var s = session()
        s.start(at: 0)
        s.interrupt(at: 12)
        s.resume(at: 60)
        // §4: the gap is recorded as a boundary rather than silently ignored, so the transcript
        // can show that something was missed.
        XCTAssertEqual(s.segmentBoundariesMs, [12_000])
    }

    func testBookmarksAreRelativeToRecordedTimeNotWallClock() {
        var s = session()
        s.start(at: 0)
        s.addBookmark(at: 30, label: "exam hint")
        s.interrupt(at: 40)
        s.resume(at: 100)        // a minute of phone call
        s.addBookmark(at: 110, label: "after the call")

        XCTAssertEqual(s.bookmarks.count, 2)
        XCTAssertEqual(s.bookmarks[0].atMs, 30_000)
        XCTAssertEqual(s.bookmarks[0].label, "exam hint")
        // 40 s recorded before the call + 10 s after it.
        XCTAssertEqual(s.bookmarks[1].atMs, 50_000)
    }

    func testBookmarkWhileInterruptedIsIgnored() {
        var s = session()
        s.start(at: 0)
        s.interrupt(at: 10)
        s.addBookmark(at: 20, label: "during a call")
        XCTAssertTrue(s.bookmarks.isEmpty)
    }

    func testFinishFreezesTheDuration() {
        var s = session()
        s.start(at: 0)
        s.finish(at: 90)
        XCTAssertEqual(s.state, .finished)
        XCTAssertEqual(s.elapsed(at: 10_000), 90, accuracy: 0.001)
        XCTAssertEqual(s.durationSeconds, 90)
    }

    func testFinishWhileInterruptedStillEndsCleanly() {
        var s = session()
        s.start(at: 0)
        s.interrupt(at: 25)
        s.finish(at: 400)
        // The call never ended; the recording is still 25 seconds long, not 400.
        XCTAssertEqual(s.state, .finished)
        XCTAssertEqual(s.durationSeconds, 25)
    }

    func testDoubleStartIsIgnored() {
        var s = session()
        s.start(at: 0)
        s.start(at: 50)
        XCTAssertEqual(s.elapsed(at: 100), 100, accuracy: 0.001)
    }

    func testResumeWithoutInterruptionIsIgnored() {
        var s = session()
        s.start(at: 0)
        s.resume(at: 10)
        XCTAssertEqual(s.state, .recording)
        XCTAssertTrue(s.segmentBoundariesMs.isEmpty)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `./Scripts/run-tests.sh`
Expected: FAIL — `RecordingSession` is undefined.

- [ ] **Step 3: Write the session**

`Sources/MurmurKit/Capture/RecordingSession.swift`:

```swift
import Foundation

/// The bookkeeping for one recording: how long it has actually been capturing, where the user
/// dropped bookmarks, and what a phone call did to both.
///
/// Deliberately free of `AVFoundation`. All time arrives as a monotonic `TimeInterval` supplied
/// by the caller, which is what makes a sixty-second phone call testable in microseconds.
public struct RecordingSession: Equatable, Sendable {

    public enum State: Equatable, Sendable {
        case idle
        case recording
        /// Paused by the system — almost always an incoming call.
        case interrupted
        case finished
    }

    public let clientId: UUID
    public let type: CaptureType
    /// Wall-clock start, for the payload. Not used for any arithmetic.
    public let startedAt: Date

    public private(set) var state: State = .idle
    public private(set) var bookmarks: [CaptureBookmark] = []
    /// Recorded-time offsets, in ms, where capture stopped and later resumed.
    public private(set) var segmentBoundariesMs: [Int] = []

    /// Total recorded seconds banked before the current run began. Interruptions bank time and
    /// reset the mark, which is how interrupted time is excluded without any clock arithmetic
    /// at read time.
    private var bankedSeconds: TimeInterval = 0
    private var runStartedAt: TimeInterval?

    public init(clientId: UUID = UUID(), type: CaptureType, startedAt: Date = Date()) {
        self.clientId = clientId
        self.type = type
        self.startedAt = startedAt
    }

    // MARK: - Transitions

    public mutating func start(at now: TimeInterval) {
        guard state == .idle else { return }
        state = .recording
        runStartedAt = now
    }

    public mutating func interrupt(at now: TimeInterval) {
        guard state == .recording else { return }
        bankedSeconds = elapsed(at: now)
        runStartedAt = nil
        state = .interrupted
        segmentBoundariesMs.append(Int((bankedSeconds * 1000).rounded()))
    }

    public mutating func resume(at now: TimeInterval) {
        guard state == .interrupted else { return }
        runStartedAt = now
        state = .recording
    }

    public mutating func finish(at now: TimeInterval) {
        guard state == .recording || state == .interrupted else { return }
        bankedSeconds = elapsed(at: now)
        runStartedAt = nil
        state = .finished
    }

    // MARK: - Reading

    /// Seconds of audio actually captured. Excludes time spent interrupted.
    public func elapsed(at now: TimeInterval) -> TimeInterval {
        guard let runStartedAt else { return bankedSeconds }
        return bankedSeconds + max(0, now - runStartedAt)
    }

    /// Final length, valid once finished.
    public var durationSeconds: Int {
        Int(bankedSeconds.rounded())
    }

    public mutating func addBookmark(at now: TimeInterval, label: String? = nil) {
        // Only while actually capturing: a bookmark dropped during a phone call would point at
        // audio that does not exist.
        guard state == .recording else { return }
        bookmarks.append(CaptureBookmark(atMs: Int((elapsed(at: now) * 1000).rounded()), label: label))
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `./Scripts/run-tests.sh`
Expected: PASS — 10 new tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Capture/RecordingSession.swift Tests/MurmurTests/RecordingSessionTests.swift Scripts/run-tests.sh
git commit -m "feat(kit): recording session state machine with interruption handling"
```

---

### Task 4: Disk space guard

§4 requires checking space before recording and monitoring during, with a warning while there is still time to act. A lecture that dies at minute 70 because the phone filled up is the worst possible failure.

**Files:**
- Create: `Sources/MurmurKit/Capture/DiskSpaceGuard.swift`
- Test: `Tests/MurmurTests/DiskSpaceGuardTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `DiskSpaceGuard(bytesPerSecond:provider:)` where `provider: @Sendable () -> Int64`
  - `canRecord(forSeconds:) -> Bool`, `maximumRecordableSeconds -> Int`
  - `Warning` — `.none | .low(remainingSeconds: Int) | .critical(remainingSeconds: Int)`, via `warning(afterSeconds:)`
  - `DiskSpaceGuard.aacBytesPerSecond` — 4000 (32 kbps mono)

- [ ] **Step 1: Write the failing test**

`Tests/MurmurTests/DiskSpaceGuardTests.swift`:

```swift
import XCTest
@testable import MurmurKit

final class DiskSpaceGuardTests: XCTestCase {

    private func guardWith(freeBytes: Int64) -> DiskSpaceGuard {
        DiskSpaceGuard(bytesPerSecond: 4000, provider: { freeBytes })
    }

    func testRefusesToStartWithoutRoomForTheReserve() {
        // 4 MB free is about 16 minutes of audio, but the reserve exists so the phone is not
        // left with zero bytes for anything else.
        let g = guardWith(freeBytes: 4_000_000)
        XCTAssertFalse(g.canRecord(forSeconds: 5400))
    }

    func testAllowsAFullLectureWhenThereIsRoom() {
        // 90 minutes at 4 KB/s is ~21.6 MB; 500 MB is plenty.
        XCTAssertTrue(guardWith(freeBytes: 500_000_000).canRecord(forSeconds: 5400))
    }

    func testMaximumRecordableSecondsSubtractsTheReserve() {
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 100_000, provider: { 200_000 })
        XCTAssertEqual(g.maximumRecordableSeconds, 100)
    }

    func testMaximumIsNeverNegative() {
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 500_000, provider: { 1000 })
        XCTAssertEqual(g.maximumRecordableSeconds, 0)
    }

    func testNoWarningWhileThereIsPlentyLeft() {
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 0, provider: { 3_600_000 })
        XCTAssertEqual(g.warning(afterSeconds: 10), .none)
    }

    func testLowWarningFiresWithTimeToAct() {
        // 600 s of headroom left: enough to stop, delete something, and carry on.
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 0, provider: { 600_000 })
        XCTAssertEqual(g.warning(afterSeconds: 0), .low(remainingSeconds: 600))
    }

    func testCriticalWarningFiresNearTheEnd() {
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 0, provider: { 60_000 })
        XCTAssertEqual(g.warning(afterSeconds: 0), .critical(remainingSeconds: 60))
    }

    func testWarningReadsFreeSpaceEachTimeRatherThanCaching() {
        // The user might delete a video mid-lecture. A cached reading would keep nagging.
        final class Box: @unchecked Sendable { var value: Int64 = 60_000 }
        let box = Box()
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 0, provider: { box.value })
        XCTAssertEqual(g.warning(afterSeconds: 0), .critical(remainingSeconds: 60))
        box.value = 3_600_000
        XCTAssertEqual(g.warning(afterSeconds: 0), .none)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `./Scripts/run-tests.sh`
Expected: FAIL — `DiskSpaceGuard` is undefined.

- [ ] **Step 3: Write the guard**

`Sources/MurmurKit/Capture/DiskSpaceGuard.swift`:

```swift
import Foundation

/// Decides whether there is room to record, and warns while there is still time to do something
/// about it (§4).
///
/// Free space arrives through an injected closure rather than being read directly, so the
/// interesting cases — nearly full, filling up mid-lecture, freed up again — are testable
/// without a real disk.
public struct DiskSpaceGuard: Sendable {

    public enum Warning: Equatable, Sendable {
        case none
        /// Under ten minutes of headroom.
        case low(remainingSeconds: Int)
        /// Under two minutes. The UI should be impossible to miss by this point.
        case critical(remainingSeconds: Int)
    }

    /// AAC at 32 kbps mono, the format §4 specifies.
    public static let aacBytesPerSecond: Int64 = 4000

    public let bytesPerSecond: Int64
    /// Never consumed by a recording. A phone with literally zero free bytes misbehaves in ways
    /// far worse than a truncated lecture.
    public let reserveBytes: Int64

    private let provider: @Sendable () -> Int64

    public init(
        bytesPerSecond: Int64 = DiskSpaceGuard.aacBytesPerSecond,
        reserveBytes: Int64 = 200_000_000,
        provider: @escaping @Sendable () -> Int64
    ) {
        self.bytesPerSecond = bytesPerSecond
        self.reserveBytes = reserveBytes
        self.provider = provider
    }

    /// Reads the volume the recordings directory lives on.
    public init(directory: URL, bytesPerSecond: Int64 = DiskSpaceGuard.aacBytesPerSecond) {
        self.init(bytesPerSecond: bytesPerSecond, provider: {
            let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return Int64(values?.volumeAvailableCapacityForImportantUsage ?? 0)
        })
    }

    public var maximumRecordableSeconds: Int {
        let usable = provider() - reserveBytes
        guard usable > 0, bytesPerSecond > 0 else { return 0 }
        return Int(usable / bytesPerSecond)
    }

    public func canRecord(forSeconds seconds: Int) -> Bool {
        maximumRecordableSeconds >= seconds
    }

    /// What to tell the user, given how long they have already been recording.
    public func warning(afterSeconds elapsed: Int) -> Warning {
        let remaining = maximumRecordableSeconds - elapsed
        switch remaining {
        case ..<0: return .critical(remainingSeconds: 0)
        case 0..<120: return .critical(remainingSeconds: remaining)
        case 120...600: return .low(remainingSeconds: remaining)
        default: return .none
        }
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `./Scripts/run-tests.sh`
Expected: PASS — 8 new tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Capture/DiskSpaceGuard.swift Tests/MurmurTests/DiskSpaceGuardTests.swift Scripts/run-tests.sh
git commit -m "feat(kit): disk space guard for long recordings"
```

---

### Task 5: Chunked transcription with segments

A 90-minute recording cannot be loaded into memory as one `[Float]` array and handed to the model. This splits it into chunks, transcribes each, and assembles the `TranscriptSegment` timeline the backend and the detail screen both need.

**Note on segment timing:** segments come from *chunk boundaries*, not from token-level timings. `TranscriptionResult` carries no per-word timing and FluidAudio's Parakeet path does not expose one here. Chunk boundaries are honest about what is known: each segment's `startMs`/`endMs` bound the audio that produced its text.

**Note on memory, so the claim is not overstated:** chunking bounds what the *model* sees. It does not bound what the *process* holds — the caller still passes the whole recording as one `[Float]`, ~344 MB for 90 minutes at 16 kHz, alongside a ~471 MB model. Making the process constant-memory means streaming from the audio file rather than accepting an array, which requires AVFoundation and therefore cannot live in `MurmurKit`. Task 12 is where the whole-array assumption is actually made and where it would be fixed. Recorded here rather than quietly implied to be solved.

**Files:**
- Create: `Sources/MurmurKit/Transcription/ChunkedTranscriber.swift`
- Test: `Tests/MurmurTests/ChunkedTranscriberTests.swift`

**Interfaces:**
- Consumes: `Transcriber`, `TranscriptionResult`, `StubTranscriber`, `AudioFormat` (existing); `TranscriptSegment` (Task 1).
- Produces:
  - `ChunkPlan.chunks(sampleCount:chunkSeconds:) -> [Range<Int>]`
  - `ChunkedTranscriber(transcriber:chunkSeconds:)` with
    `transcribe(_ samples: [Float], progress: (@Sendable (Double) -> Void)?) async throws -> TranscriptPayload`

- [ ] **Step 1: Write the failing test**

`Tests/MurmurTests/ChunkedTranscriberTests.swift`:

```swift
import XCTest
@testable import MurmurKit

/// Returns a different string per call so segment assembly is observable.
private actor CountingTranscriber: Transcriber {
    nonisolated var engine: TranscriptionEngine { .stub }
    private var calls = 0
    private var ready = false

    func prepare() async throws { ready = true }
    func warmUp() async {}
    func isReady() async -> Bool { ready }
    func shutdown() async { ready = false }

    func transcribe(_ samples: [Float]) async throws -> TranscriptionResult {
        calls += 1
        return TranscriptionResult(
            text: "chunk \(calls)",
            duration: Double(samples.count) / AudioFormat.sampleRate,
            processingTime: 0.01,
            engine: .stub
        )
    }
}

final class ChunkedTranscriberTests: XCTestCase {

    private let rate = Int(AudioFormat.sampleRate)

    // MARK: - Chunk planning

    func testShortAudioIsASingleChunk() {
        let chunks = ChunkPlan.chunks(sampleCount: rate * 10, chunkSeconds: 30)
        XCTAssertEqual(chunks, [0..<(rate * 10)])
    }

    func testLongAudioSplitsOnTheChunkBoundary() {
        let chunks = ChunkPlan.chunks(sampleCount: rate * 75, chunkSeconds: 30)
        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks[0], 0..<(rate * 30))
        XCTAssertEqual(chunks[1], (rate * 30)..<(rate * 60))
        XCTAssertEqual(chunks[2], (rate * 60)..<(rate * 75))
    }

    func testChunksExactlyCoverTheInputWithNoGapsOrOverlap() {
        let count = rate * 91
        let chunks = ChunkPlan.chunks(sampleCount: count, chunkSeconds: 30)
        XCTAssertEqual(chunks.first?.lowerBound, 0)
        XCTAssertEqual(chunks.last?.upperBound, count)
        for (a, b) in zip(chunks, chunks.dropFirst()) {
            XCTAssertEqual(a.upperBound, b.lowerBound, "gap or overlap between chunks")
        }
    }

    func testEmptyAudioProducesNoChunks() {
        XCTAssertTrue(ChunkPlan.chunks(sampleCount: 0, chunkSeconds: 30).isEmpty)
    }

    // MARK: - Assembly

    func testAssemblesOneSegmentPerChunkWithCorrectTimes() async throws {
        let engine = CountingTranscriber()
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)

        let payload = try await chunked.transcribe([Float](repeating: 0, count: rate * 75), progress: nil)

        XCTAssertEqual(payload.segments.count, 3)
        XCTAssertEqual(payload.segments[0].startMs, 0)
        XCTAssertEqual(payload.segments[0].endMs, 30_000)
        XCTAssertEqual(payload.segments[1].startMs, 30_000)
        XCTAssertEqual(payload.segments[2].endMs, 75_000)
    }

    func testFullTextIsTheSegmentsJoined() async throws {
        let engine = CountingTranscriber()
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)

        let payload = try await chunked.transcribe([Float](repeating: 0, count: rate * 75), progress: nil)
        XCTAssertEqual(payload.fullText, "chunk 1 chunk 2 chunk 3")
    }

    func testProgressReachesOneAndNeverGoesBackwards() async throws {
        let engine = CountingTranscriber()
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)

        final class Box: @unchecked Sendable { var values: [Double] = [] }
        let box = Box()
        _ = try await chunked.transcribe([Float](repeating: 0, count: rate * 90)) { box.values.append($0) }

        XCTAssertFalse(box.values.isEmpty)
        XCTAssertEqual(box.values.last ?? 0, 1.0, accuracy: 0.001)
        for (a, b) in zip(box.values, box.values.dropFirst()) {
            XCTAssertLessThanOrEqual(a, b)
        }
    }

    func testEmptyChunkTextIsDroppedFromSegments() async throws {
        let silent = StubTranscriber(fixedText: "   ", simulatedLatency: 0)
        try await silent.prepare()
        let chunked = ChunkedTranscriber(transcriber: silent, chunkSeconds: 30)

        let payload = try await chunked.transcribe([Float](repeating: 0, count: rate * 60), progress: nil)
        // A silent chunk contributes nothing rather than a run of blank segments the UI would
        // have to filter later.
        XCTAssertTrue(payload.segments.isEmpty)
        XCTAssertEqual(payload.fullText, "")
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `./Scripts/run-tests.sh`
Expected: FAIL — `ChunkPlan` and `ChunkedTranscriber` are undefined.

- [ ] **Step 3: Write the chunked transcriber**

`Sources/MurmurKit/Transcription/ChunkedTranscriber.swift`:

```swift
import Foundation

/// Splits a sample count into contiguous chunks. Pure arithmetic, separated out so the boundary
/// cases are testable without a model.
public enum ChunkPlan {
    public static func chunks(sampleCount: Int, chunkSeconds: Int) -> [Range<Int>] {
        guard sampleCount > 0, chunkSeconds > 0 else { return [] }
        let stride = Int(AudioFormat.sampleRate) * chunkSeconds
        var result: [Range<Int>] = []
        var start = 0
        while start < sampleCount {
            result.append(start..<min(start + stride, sampleCount))
            start += stride
        }
        return result
    }
}

/// Transcribes a long recording in fixed-length chunks.
///
/// Two reasons this exists rather than one call to `transcribe(_:)`.
///
/// **The model's working set.** Handing Parakeet 90 minutes at once makes its intermediate
/// tensors enormous; 30-second chunks keep that roughly constant regardless of lecture length.
///
/// **The timeline.** The backend and the detail screen both want `TranscriptSegment`s, and chunk
/// boundaries give honest ones — each segment's times bound exactly the audio that produced its
/// text. `TranscriptionResult` carries no per-word timing, so this is the finest granularity
/// that is actually known rather than guessed.
///
/// **What this does NOT solve:** the caller still holds the whole recording as one `[Float]`.
/// At 16 kHz that is ~86 million floats, ~344 MB, for a 90-minute lecture — on top of the
/// ~471 MB model. Chunking bounds what the *model* sees, not what the *process* holds. Making
/// the process constant-memory means streaming from the audio file instead of taking an array,
/// which needs AVFoundation and so cannot live in this target. See Task 12, which decodes the
/// file; that is where the whole-array assumption is actually made, and where it would be fixed.
public struct ChunkedTranscriber: Sendable {

    private let transcriber: any Transcriber
    /// 30 s is comfortably inside Parakeet's window and keeps progress updates frequent enough
    /// to look alive on a long lecture.
    public let chunkSeconds: Int

    public init(transcriber: any Transcriber, chunkSeconds: Int = 30) {
        self.transcriber = transcriber
        self.chunkSeconds = chunkSeconds
    }

    /// - Parameter progress: called with 0...1 after each chunk, on whatever context the caller
    ///   is running on. UI callers should hop to the main actor themselves.
    public func transcribe(
        _ samples: [Float],
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> TranscriptPayload {
        let ranges = ChunkPlan.chunks(sampleCount: samples.count, chunkSeconds: chunkSeconds)
        guard !ranges.isEmpty else {
            return TranscriptPayload(fullText: "", segments: [], engine: engineIdentifier)
        }

        var segments: [TranscriptSegment] = []
        segments.reserveCapacity(ranges.count)

        for (index, range) in ranges.enumerated() {
            try Task.checkCancellation()

            let chunk = Array(samples[range])
            let result = try await transcriber.transcribe(chunk)

            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                segments.append(TranscriptSegment(
                    text: text,
                    startMs: millis(forSample: range.lowerBound),
                    endMs: millis(forSample: range.upperBound)
                ))
            }

            progress?(Double(index + 1) / Double(ranges.count))
        }

        return TranscriptPayload(
            fullText: segments.map(\.text).joined(separator: " "),
            segments: segments,
            engine: engineIdentifier
        )
    }

    /// The string the backend stores in `transcripts.engine`.
    private var engineIdentifier: String {
        switch transcriber.engine {
        case .parakeet: return "parakeet-tdt-v3"
        case .whisperKit: return "whisperkit"
        case .stub: return "stub"
        }
    }

    private func millis(forSample sample: Int) -> Int {
        Int((Double(sample) / AudioFormat.sampleRate * 1000).rounded())
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `./Scripts/run-tests.sh`
Expected: PASS — 8 new tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Transcription/ChunkedTranscriber.swift Tests/MurmurTests/ChunkedTranscriberTests.swift Scripts/run-tests.sh
git commit -m "feat(kit): chunked transcription producing a segment timeline"
```

---

### Task 6: API client

Talks to the deployed backend. Request building, the auth header, and — the part worth testing — turning every failure mode into something the sync queue can make a sensible retry decision from.

**Files:**
- Create: `Sources/MurmurKit/Sync/MurmurAPIClient.swift`
- Test: `Tests/MurmurTests/MurmurAPIClientTests.swift`

**Interfaces:**
- Consumes: `CapturePayload` (Task 1).
- Produces:
  - `APIError` — `.unauthorized | .forbidden | .rejected(String) | .server(Int) | .transport(String)`, with `isRetryable: Bool`
  - `SyncOutcome { id: String, created: Bool }`
  - `DeviceRegistration { id: String, name: String, key: String }`
  - `protocol CaptureSyncing: Sendable { func sync(_ payload: CapturePayload) async throws -> SyncOutcome }`
  - `MurmurAPIClient(baseURL:deviceKey:session:)` conforming to `CaptureSyncing`, plus
    `static func register(name:baseURL:bootstrapSecret:session:) async throws -> DeviceRegistration`

- [ ] **Step 1: Write the failing test**

`Tests/MurmurTests/MurmurAPIClientTests.swift`:

```swift
import XCTest
@testable import MurmurKit

/// Intercepts requests so the client is tested against exact responses rather than a live API.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var lastRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lastRequest = request
        let (status, body) = Self.handler?(request) ?? (200, Data())
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class MurmurAPIClientTests: XCTestCase {

    private let base = URL(string: "https://example.test")!

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }

    private func payload() -> CapturePayload {
        CapturePayload(
            clientId: UUID(), type: .lecture, title: "Lecture",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 60,
            transcript: TranscriptPayload(fullText: "Hello.", segments: [], engine: "parakeet-tdt-v3")
        )
    }

    override func tearDown() {
        StubProtocol.handler = nil
        StubProtocol.lastRequest = nil
        super.tearDown()
    }

    func testSendsTheBearerTokenAndJsonContentType() async throws {
        StubProtocol.handler = { _ in (201, #"{"id":"abc","created":true}"#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        _ = try await client.sync(payload())

        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/captures")
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer mk_test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "content-type"), "application/json")
    }

    func testParsesACreatedResponse() async throws {
        StubProtocol.handler = { _ in (201, #"{"id":"cap_1","created":true}"#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let outcome = try await client.sync(payload())
        XCTAssertEqual(outcome.id, "cap_1")
        XCTAssertTrue(outcome.created)
    }

    func testParsesAnIdempotentReplayAsSuccessNotFailure() async throws {
        StubProtocol.handler = { _ in (200, #"{"id":"cap_1","created":false}"#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        // 200 + created:false is what a resend looks like. Treating it as an error would make
        // the queue retry forever against a server that has already stored the lecture.
        let outcome = try await client.sync(payload())
        XCTAssertFalse(outcome.created)
        XCTAssertEqual(outcome.id, "cap_1")
    }

    func testUnauthorizedIsNotRetryable() async {
        StubProtocol.handler = { _ in (401, #"{"error":"unauthorized","reason":"revoked"}"#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_bad", session: makeSession())

        do {
            _ = try await client.sync(payload())
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .unauthorized)
            // A revoked key will still be revoked in ten minutes. Retrying wastes battery and
            // hides the real problem from the user.
            XCTAssertFalse(error.isRetryable)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testRejectedPayloadIsNotRetryable() async {
        StubProtocol.handler = { _ in
            (400, #"{"error":"invalid_payload","detail":"title must be a non-empty string"}"#.data(using: .utf8)!)
        }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        do {
            _ = try await client.sync(payload())
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .rejected("title must be a non-empty string"))
            XCTAssertFalse(error.isRetryable)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testServerErrorIsRetryable() async {
        StubProtocol.handler = { _ in (503, Data()) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        do {
            _ = try await client.sync(payload())
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .server(503))
            XCTAssertTrue(error.isRetryable)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testRegistrationSendsTheBootstrapSecretHeader() async throws {
        StubProtocol.handler = { _ in
            (201, #"{"id":"dev_1","name":"iPhone","key":"mk_secret"}"#.data(using: .utf8)!)
        }
        let registration = try await MurmurAPIClient.register(
            name: "iPhone", baseURL: base, bootstrapSecret: "shhh", session: makeSession()
        )

        XCTAssertEqual(registration.key, "mk_secret")
        XCTAssertEqual(StubProtocol.lastRequest?.value(forHTTPHeaderField: "x-bootstrap-secret"), "shhh")
    }

    func testRegistrationWithoutTheSecretSurfacesForbidden() async {
        StubProtocol.handler = { _ in (403, #"{"error":"forbidden"}"#.data(using: .utf8)!) }
        do {
            _ = try await MurmurAPIClient.register(
                name: "iPhone", baseURL: base, bootstrapSecret: "wrong", session: makeSession()
            )
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .forbidden)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `./Scripts/run-tests.sh`
Expected: FAIL — `MurmurAPIClient` is undefined.

- [ ] **Step 3: Write the client**

`Sources/MurmurKit/Sync/MurmurAPIClient.swift`:

```swift
import Foundation

public enum APIError: LocalizedError, Equatable, Sendable {
    /// The device key is missing, unknown or revoked.
    case unauthorized
    /// The bootstrap secret was wrong or absent.
    case forbidden
    /// The server understood the request and refused it. Resending unchanged will not help.
    case rejected(String)
    case server(Int)
    case transport(String)

    /// Whether trying again later could plausibly succeed.
    ///
    /// This is the only thing the queue needs from an error, and getting it wrong is expensive
    /// in both directions: retrying a rejected payload loops forever, and giving up on a 503
    /// loses a lecture to a thirty-second outage.
    public var isRetryable: Bool {
        switch self {
        case .server, .transport: return true
        case .unauthorized, .forbidden, .rejected: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unauthorized: return "This device is not authorised. Register it again in Settings."
        case .forbidden: return "Registration was refused."
        case .rejected(let detail): return "The server rejected this recording: \(detail)"
        case .server(let code): return "The server had a problem (HTTP \(code)). It will retry."
        case .transport(let detail): return "Could not reach the server: \(detail)"
        }
    }
}

public struct SyncOutcome: Equatable, Sendable {
    public let id: String
    /// False when the server already had this `clientId` — a successful idempotent replay.
    public let created: Bool

    // Explicitly public: this is the return type of a public protocol method, and a synthesised
    // memberwise initialiser is only internal. Without this, nothing outside MurmurKit could
    // implement `CaptureSyncing` — including a test double in the iOS app target.
    public init(id: String, created: Bool) {
        self.id = id
        self.created = created
    }
}

public struct DeviceRegistration: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    /// Returned exactly once. Store it in the Keychain immediately; it cannot be fetched again.
    public let key: String
}

/// The seam the sync queue depends on, so the queue's tests need no network at all.
public protocol CaptureSyncing: Sendable {
    func sync(_ payload: CapturePayload) async throws -> SyncOutcome
}

public struct MurmurAPIClient: CaptureSyncing {

    private let baseURL: URL
    private let deviceKey: String
    private let session: URLSession

    public init(baseURL: URL, deviceKey: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.deviceKey = deviceKey
        self.session = session
    }

    public func sync(_ payload: CapturePayload) async throws -> SyncOutcome {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/captures"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(deviceKey)", forHTTPHeaderField: "authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try CapturePayload.encoder.encode(payload)

        let (data, status) = try await send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        struct Response: Decodable { let id: String; let created: Bool }
        do {
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            return SyncOutcome(id: decoded.id, created: decoded.created)
        } catch {
            throw APIError.rejected("unreadable response from the server")
        }
    }

    public static func register(
        name: String,
        baseURL: URL,
        bootstrapSecret: String,
        session: URLSession = .shared
    ) async throws -> DeviceRegistration {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/devices"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(bootstrapSecret, forHTTPHeaderField: "x-bootstrap-secret")
        request.httpBody = try JSONEncoder().encode(["name": name])

        let (data, status) = try await send(request, using: session)
        try throwIfFailure(status: status, data: data)

        do {
            return try JSONDecoder().decode(DeviceRegistration.self, from: data)
        } catch {
            throw APIError.rejected("unreadable registration response")
        }
    }

    // MARK: - Plumbing

    private func send(_ request: URLRequest, using session: URLSession) async throws -> (Data, Int) {
        try await Self.send(request, using: session)
    }

    private static func send(_ request: URLRequest, using session: URLSession) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (data, status)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
    }

    private static func throwIfFailure(status: Int, data: Data) throws {
        switch status {
        case 200...299:
            return
        case 401:
            throw APIError.unauthorized
        case 403:
            throw APIError.forbidden
        case 400...499:
            // `detail` when the payload was malformed, `error` otherwise. Neither ever contains
            // credential material — the backend is careful about that and so is this.
            let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let detail = (body?["detail"] as? String) ?? (body?["error"] as? String) ?? "HTTP \(status)"
            throw APIError.rejected(detail)
        default:
            throw APIError.server(status)
        }
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `./Scripts/run-tests.sh`
Expected: PASS — 8 new tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Sync/MurmurAPIClient.swift Tests/MurmurTests/MurmurAPIClientTests.swift Scripts/run-tests.sh
git commit -m "feat(kit): API client for device registration and capture sync"
```

---

### Task 7: Persistent sync queue

The piece that makes "record on a plane" work. A durable on-disk queue, not a fire-and-forget request.

> **Swift 6 note:** `XCTAssertEqual(await x, y)` does not compile. The assertion macros take
> `@autoclosure` parameters, which are not async, so an `await` inside one is a hard error rather
> than a warning. Hoist the awaited value into a local first. This bit the original draft of the
> tests below.

**Files:**
- Create: `Sources/MurmurKit/Sync/SyncQueue.swift`
- Test: `Tests/MurmurTests/SyncQueueTests.swift`

**Interfaces:**
- Consumes: `CapturePayload` (Task 1), `BackoffPolicy` (Task 2), `CaptureSyncing`/`APIError` (Task 6).
- Produces:
  - `QueuedCapture { payload, failureCount, lastAttemptAt, isParked }`
  - `actor SyncQueue(directory:client:policy:now:)` with `enqueue(_:)`, `pending()`, `drain() async -> DrainReport`, `retryParked()`
  - `DrainReport { synced: Int, deferred: Int, parked: Int }`

- [ ] **Step 1: Write the failing test**

`Tests/MurmurTests/SyncQueueTests.swift`:

```swift
import XCTest
@testable import MurmurKit

private actor FakeClient: CaptureSyncing {
    enum Behaviour: Sendable { case succeed, failRetryable, failPermanent }
    private var behaviour: Behaviour
    private(set) var calls = 0

    init(_ behaviour: Behaviour) { self.behaviour = behaviour }
    func set(_ new: Behaviour) { behaviour = new }

    func sync(_ payload: CapturePayload) async throws -> SyncOutcome {
        calls += 1
        switch behaviour {
        case .succeed: return SyncOutcome(id: "cap_\(calls)", created: true)
        case .failRetryable: throw APIError.server(503)
        case .failPermanent: throw APIError.rejected("title must be a non-empty string")
        }
    }
}

final class SyncQueueTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("murmur-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func payload(title: String = "Lecture") -> CapturePayload {
        CapturePayload(
            clientId: UUID(), type: .lecture, title: title,
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 60,
            transcript: TranscriptPayload(fullText: "Hello.", segments: [], engine: "parakeet-tdt-v3")
        )
    }

    func testEnqueuedItemSurvivesANewQueueInstance() async throws {
        let first = SyncQueue(directory: directory, client: FakeClient(.succeed))
        try await first.enqueue(payload(title: "Thermodynamics"))

        // Simulates the app being killed and relaunched. If this fails, a lecture recorded just
        // before a crash is gone.
        let second = SyncQueue(directory: directory, client: FakeClient(.succeed))
        let pending = await second.pending()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.payload.title, "Thermodynamics")
    }

    func testSuccessfulDrainRemovesTheItem() async throws {
        let queue = SyncQueue(directory: directory, client: FakeClient(.succeed))
        try await queue.enqueue(payload())

        let report = await queue.drain()
        XCTAssertEqual(report.synced, 1)
        let pending = await queue.pending()
        XCTAssertTrue(pending.isEmpty)
    }

    func testRetryableFailureKeepsTheItemAndCountsIt() async throws {
        let queue = SyncQueue(directory: directory, client: FakeClient(.failRetryable))
        try await queue.enqueue(payload())

        let report = await queue.drain()
        XCTAssertEqual(report.synced, 0)
        XCTAssertEqual(report.deferred, 1)

        let pending = await queue.pending()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.failureCount, 1)
    }

    func testPermanentFailureParksTheItemInsteadOfRetryingForever() async throws {
        let queue = SyncQueue(directory: directory, client: FakeClient(.failPermanent))
        try await queue.enqueue(payload())

        let report = await queue.drain()
        XCTAssertEqual(report.parked, 1)

        // Parked, not deleted: the transcript is still the user's, and a 400 is usually a bug we
        // will fix and re-drive rather than a reason to destroy a lecture.
        let pending = await queue.pending()
        XCTAssertEqual(pending.count, 1)
        XCTAssertTrue(pending.first?.isParked == true)
    }

    func testABackedOffItemIsSkippedUntilItsDelayElapses() async throws {
        final class Clock: @unchecked Sendable { var now: Date = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let client = FakeClient(.failRetryable)
        let queue = SyncQueue(
            directory: directory, client: client,
            policy: BackoffPolicy(base: 60, multiplier: 2, maximum: 600, maximumAttempts: 5, jitter: 0),
            now: { clock.now }
        )
        try await queue.enqueue(payload())

        _ = await queue.drain()
        var calls = await client.calls
        XCTAssertEqual(calls, 1)

        // Ten seconds later the 60 s backoff has not elapsed: no second request.
        clock.now = Date(timeIntervalSince1970: 10)
        _ = await queue.drain()
        var calls = await client.calls
        XCTAssertEqual(calls, 1)

        // Past the delay, it tries again.
        clock.now = Date(timeIntervalSince1970: 120)
        _ = await queue.drain()
        calls = await client.calls
        XCTAssertEqual(calls, 2)
    }

    func testItemIsParkedOnceAttemptsAreExhausted() async throws {
        final class Clock: @unchecked Sendable { var now: Date = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let queue = SyncQueue(
            directory: directory, client: FakeClient(.failRetryable),
            policy: BackoffPolicy(base: 1, multiplier: 1, maximum: 1, maximumAttempts: 3, jitter: 0),
            now: { clock.now }
        )
        try await queue.enqueue(payload())

        for i in 1...4 {
            clock.now = Date(timeIntervalSince1970: Double(i) * 10)
            _ = await queue.drain()
        }

        let pending = await queue.pending()
        XCTAssertTrue(pending.first?.isParked == true)
    }

    func testRetryParkedPutsAnItemBackInPlay() async throws {
        let client = FakeClient(.failPermanent)
        let queue = SyncQueue(directory: directory, client: client)
        try await queue.enqueue(payload())
        _ = await queue.drain()
        var pending = await queue.pending()
        XCTAssertTrue(pending.first?.isParked == true)

        await client.set(.succeed)
        await queue.retryParked()
        let report = await queue.drain()

        XCTAssertEqual(report.synced, 1)
        pending = await queue.pending()
        XCTAssertTrue(pending.isEmpty)
    }

    func testDrainKeepsGoingAfterOneItemFails() async throws {
        let queue = SyncQueue(directory: directory, client: FakeClient(.failRetryable))
        try await queue.enqueue(payload(title: "First"))
        try await queue.enqueue(payload(title: "Second"))

        // One bad lecture must not block the one behind it.
        let report = await queue.drain()
        XCTAssertEqual(report.deferred, 2)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `./Scripts/run-tests.sh`
Expected: FAIL — `SyncQueue` is undefined.

- [ ] **Step 3: Write the queue**

`Sources/MurmurKit/Sync/SyncQueue.swift`:

```swift
import Foundation

/// One capture waiting to reach the server, plus how badly it has been going.
public struct QueuedCapture: Codable, Equatable, Sendable {
    public var payload: CapturePayload
    public var failureCount: Int
    public var lastAttemptAt: Date?
    /// Set when the item has run out of retries or was refused outright. It stays on disk;
    /// the user can re-drive it from the UI.
    public var isParked: Bool

    public init(payload: CapturePayload, failureCount: Int = 0, lastAttemptAt: Date? = nil, isParked: Bool = false) {
        self.payload = payload
        self.failureCount = failureCount
        self.lastAttemptAt = lastAttemptAt
        self.isParked = isParked
    }
}

public struct DrainReport: Equatable, Sendable {
    public var synced = 0
    public var deferred = 0
    public var parked = 0

    // Public for the same reason as `SyncOutcome`: a synthesised memberwise initialiser is only
    // internal, and this is returned from a public API.
    public init(synced: Int = 0, deferred: Int = 0, parked: Int = 0) {
        self.synced = synced
        self.deferred = deferred
        self.parked = parked
    }
}

/// A durable outbox for transcripts.
///
/// Every item is a file on disk, written before any network call is attempted. That ordering is
/// the whole design: the app can be killed at any moment — by a crash, by the system reclaiming
/// memory, by the user — and the lecture is still there on relaunch.
///
/// Retrying is safe because sync is idempotent on `clientId`: the server turns a resend into an
/// update. Nothing here ever regenerates that id.
public actor SyncQueue {

    private let directory: URL
    private let client: any CaptureSyncing
    private let policy: BackoffPolicy
    private let now: @Sendable () -> Date

    public init(
        directory: URL,
        client: any CaptureSyncing,
        policy: BackoffPolicy = .standard,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self.client = client
        self.policy = policy
        self.now = now
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - Reading and writing

    private func url(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString.lowercased()).json")
    }

    /// Sorted by `clientId` so ordering is deterministic across runs and platforms — directory
    /// enumeration order is not.
    public func pending() -> [QueuedCapture] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? CapturePayload.decoder.decode(QueuedCapture.self, from: data)
            }
            .sorted { $0.payload.clientId.uuidString < $1.payload.clientId.uuidString }
    }

    private func write(_ item: QueuedCapture) throws {
        let data = try CapturePayload.encoder.encode(item)
        // `.atomic` so a crash mid-write cannot leave a half-written lecture that fails to
        // decode on relaunch — which would look exactly like losing it.
        try data.write(to: url(for: item.payload.clientId), options: .atomic)
    }

    public func enqueue(_ payload: CapturePayload) throws {
        try write(QueuedCapture(payload: payload))
    }

    public func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(for: id))
    }

    /// Un-park everything, for a "try again" button.
    public func retryParked() {
        for var item in pending() where item.isParked {
            item.isParked = false
            item.failureCount = 0
            item.lastAttemptAt = nil
            try? write(item)
        }
    }

    // MARK: - Draining

    /// Attempt every item that is due. Never throws: a queue that gives up on the first failure
    /// is not a queue.
    public func drain() async -> DrainReport {
        var report = DrainReport()

        for var item in pending() {
            if item.isParked { continue }
            guard isDue(item) else {
                report.deferred += 1
                continue
            }

            do {
                _ = try await client.sync(item.payload)
                remove(item.payload.clientId)
                report.synced += 1
            } catch {
                item.failureCount += 1
                item.lastAttemptAt = now()

                let retryable = (error as? APIError)?.isRetryable ?? true
                if !retryable || !policy.shouldRetry(after: item.failureCount) {
                    item.isParked = true
                    report.parked += 1
                } else {
                    report.deferred += 1
                }
                try? write(item)
            }
        }

        return report
    }

    private func isDue(_ item: QueuedCapture) -> Bool {
        guard let last = item.lastAttemptAt else { return true }
        return now().timeIntervalSince(last) >= policy.delay(forAttempt: item.failureCount)
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `./Scripts/run-tests.sh`
Expected: PASS — 8 new tests, **116 across the suite**. Check the exact number, not a rough
one: a vague expectation is what lets a silently-skipped test through, and this file is entirely
async — the category that used to not run at all.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Sync/SyncQueue.swift Tests/MurmurTests/SyncQueueTests.swift Scripts/run-tests.sh
git commit -m "feat(kit): durable sync queue with backoff and parking"
```

---

## Xcode gate

**Tasks 8–12 require Xcode.** Everything above runs on the Command Line Tools through
`Scripts/run-tests.sh`. Nothing below can even be compiled without a full Xcode install and an
iOS SDK.

Before starting Task 8, confirm:

```bash
xcode-select -p                 # must NOT be /Library/Developer/CommandLineTools
xcodebuild -version
xcodebuild -showsdks | grep -i iphoneos
```

If Xcode is present but `xcode-select` still points at the Command Line Tools:
`sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`

---

### Task 8: iOS app target, and proving MurmurKit compiles for iOS

The first task that needs Xcode, and deliberately the smallest. **MurmurKit has never been
compiled for iOS** — it was written to be iOS-capable and the restriction was enforced by review,
not by a compiler. This task finds out whether that held, before any UI is built on top of it.

**Files:**
- Create: `ios/MurmurNotes.xcodeproj` (via Xcode)
- Create: `ios/MurmurNotes/MurmurNotesApp.swift`
- Create: `ios/MurmurNotes/Info.plist` entries for background audio and microphone
- Modify: `Scripts/build-ios.sh` (create)

**Interfaces:**
- Consumes: the `MurmurKit` library product.
- Produces: an app that launches on the simulator and prints a transcriber's readiness.

- [ ] **Step 1: Verify MurmurKit builds for iOS before creating any app**

```bash
xcodebuild -scheme MurmurKit -destination 'generic/platform=iOS' build 2>&1 | tail -30
```

Expected: BUILD SUCCEEDED. **If it fails, stop and report the errors rather than working around
them.** The two likely causes, in order: FluidAudio pulling in something macOS-only, and a
`Foundation` API in MurmurKit that is macOS-only. Both are real findings worth surfacing, not
things to patch over by excluding files.

- [ ] **Step 2: Create the app project**

The original draft of this step said "In Xcode: File → New → Project". That is unexecutable by
anything without hands, and this plan is run by agents. The project is therefore checked in as a
hand-written `project.pbxproj` rather than generated — no XcodeGen dependency, and the file is
reviewable in a diff like everything else.

**This step is done by the orchestrator, not a task agent**, because getting a `pbxproj` right is
iterative and its verification is simply "does `xcodebuild` succeed". See `ios/` in the
repository. The structure is:

```
ios/
  MurmurNotes.xcodeproj/project.pbxproj   # one app target, local SPM dependency on MurmurKit
  MurmurNotes/MurmurNotesApp.swift
  MurmurNotes/Info.plist
```

Key details a reader will want:
- The app target depends on the **`MurmurKit` library product** via `XCLocalSwiftPackageReference`
  pointing at the repository root, so there is one copy of the source, not a fork.
- `IPHONEOS_DEPLOYMENT_TARGET` is 17.0, matching `Package.swift`.
- `PRODUCT_BUNDLE_IDENTIFIER` is `com.aariznanji.murmurnotes` — deliberately *not* the macOS app's
  `com.aariznanji.murmur`, which has its own TCC grants that must not be disturbed.
- `CODE_SIGNING_ALLOWED = NO` for simulator builds, so CI and agents can build without an
  identity. A physical-device build in Task 12 needs a real one.

- [ ] **Step 4: Write the app entry point**

`ios/MurmurNotes/MurmurNotesApp.swift`:

```swift
import SwiftUI
import MurmurKit

@main
struct MurmurNotesApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 12) {
                Text("Murmur Notes").font(.largeTitle.bold())
                // Proves MurmurKit is linked and callable from iOS, which is the only thing
                // this task is trying to establish.
                Text("Audio format: \(Int(AudioFormat.sampleRate)) Hz mono")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
```

- [ ] **Step 5: Build and run on the simulator**

```bash
xcodebuild -project ios/MurmurNotes.xcodeproj -scheme MurmurNotes \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -20
```

Expected: BUILD SUCCEEDED, and the app shows "Audio format: 16000 Hz mono" when run.

- [ ] **Step 6: Commit**

```bash
git add ios/ Scripts/build-ios.sh
git commit -m "feat(ios): app target linking MurmurKit, verified to compile for iOS"
```

---

### Task 9: Audio recording service

The path that must not fail. AVFoundation lives here and nowhere else; the decisions it makes are
delegated to `RecordingSession` from Task 3, which is already tested.

**Files:**
- Create: `ios/MurmurNotes/Recording/AudioRecorderService.swift`

**Interfaces:**
- Consumes: `RecordingSession`, `DiskSpaceGuard`, `CaptureType` (Tasks 3, 4, 1).
- Produces: `@MainActor @Observable final class AudioRecorderService` with `start(type:title:) throws`, `stop() -> URL?`, `addBookmark(label:)`, and observable `state`, `elapsed`, `level`, `diskWarning`.

- [ ] **Step 1: Write the service**

`ios/MurmurNotes/Recording/AudioRecorderService.swift`:

```swift
import AVFoundation
import Foundation
import MurmurKit
import Observation

/// Records a lecture to disk as AAC, and survives everything a phone does during one.
///
/// Deliberately unclever, because a lecture happens once (§4):
/// - `AVAudioRecorder` writes continuously to a file, so a crash costs seconds, not the lecture.
/// - The audio background mode keeps it running through screen lock.
/// - Interruptions pause and resume; the gap becomes a segment boundary rather than silence
///   nobody knows about.
///
/// Every decision about *what the interruption means* lives in `RecordingSession`, which is pure
/// and tested. This class is the plumbing that feeds it.
@MainActor
@Observable
public final class AudioRecorderService {

    public enum RecordingError: LocalizedError {
        case microphoneDenied
        case notEnoughSpace(minutesAvailable: Int)
        case engineFailed(String)

        public var errorDescription: String? {
            switch self {
            case .microphoneDenied:
                return "Murmur needs microphone access to record. Enable it in Settings."
            case .notEnoughSpace(let minutes):
                return "Not enough free space — only about \(minutes) minutes could be recorded. Free up space and try again."
            case .engineFailed(let detail):
                return "Recording could not start: \(detail)"
            }
        }
    }

    public private(set) var session: RecordingSession?
    public private(set) var level: Float = 0
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var diskWarning: DiskSpaceGuard.Warning = .none

    private var recorder: AVAudioRecorder?
    private var fileURL: URL?
    private var ticker: Timer?
    private let guardian: DiskSpaceGuard

    public init() {
        guardian = DiskSpaceGuard(directory: Self.recordingsDirectory)
    }

    public static var recordingsDirectory: URL {
        let base = URL.documentsDirectory.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    // MARK: - Lifecycle

    public func start(type: CaptureType, title: String) throws {
        // Refuse before recording rather than dying at minute 70.
        guard guardian.canRecord(forSeconds: 3600) else {
            throw RecordingError.notEnoughSpace(minutesAvailable: guardian.maximumRecordableSeconds / 60)
        }

        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playAndRecord, mode: .spokenAudio, options: [.allowBluetooth])
            try audio.setActive(true)
        } catch {
            throw RecordingError.engineFailed(error.localizedDescription)
        }

        var newSession = RecordingSession(type: type)
        let url = Self.recordingsDirectory
            .appendingPathComponent("\(newSession.clientId.uuidString.lowercased()).m4a")

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]

        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.record() else {
                throw RecordingError.engineFailed("the recorder refused to start")
            }
            self.recorder = recorder
            self.fileURL = url
        } catch let error as RecordingError {
            throw error
        } catch {
            throw RecordingError.engineFailed(error.localizedDescription)
        }

        newSession.start(at: ProcessInfo.processInfo.systemUptime)
        session = newSession
        observeInterruptions()
        startTicking()
    }

    public func stop() -> URL? {
        ticker?.invalidate(); ticker = nil
        recorder?.stop(); recorder = nil
        session?.finish(at: ProcessInfo.processInfo.systemUptime)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        NotificationCenter.default.removeObserver(self)
        return fileURL
    }

    public func addBookmark(label: String? = nil) {
        session?.addBookmark(at: ProcessInfo.processInfo.systemUptime, label: label)
    }

    // MARK: - Interruptions

    private func observeInterruptions() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in self?.handle(note) }
        }
    }

    private func handle(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }

        let now = ProcessInfo.processInfo.systemUptime
        switch type {
        case .began:
            recorder?.pause()
            session?.interrupt(at: now)
        case .ended:
            // Only resume if the system says we may. Forcing it fights whatever took the session.
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map {
                AVAudioSession.InterruptionOptions(rawValue: $0)
            }
            guard options?.contains(.shouldResume) == true else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            if recorder?.record() == true { session?.resume(at: now) }
        @unknown default:
            break
        }
    }

    // MARK: - Metering

    private func startTicking() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let recorder, let session else { return }
        recorder.updateMeters()
        // dBFS is logarithmic and mostly negative; map the useful -50...0 band onto 0...1.
        let db = recorder.averagePower(forChannel: 0)
        level = max(0, min(1, (db + 50) / 50))

        elapsed = session.elapsed(at: ProcessInfo.processInfo.systemUptime)
        diskWarning = guardian.warning(afterSeconds: Int(elapsed))
    }
}
```

- [ ] **Step 2: Build**

```bash
xcodebuild -project ios/MurmurNotes.xcodeproj -scheme MurmurNotes \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -20
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 3: Commit**

```bash
git add ios/MurmurNotes/Recording/
git commit -m "feat(ios): AVAudioSession recording service with interruption handling"
```

---

### Task 10: Device enrolment and Keychain storage

Before anything can sync, the phone needs a device key — issued once, stored in the Keychain,
never in `UserDefaults`.

**Files:**
- Create: `ios/MurmurNotes/Sync/KeychainStore.swift`
- Create: `ios/MurmurNotes/Sync/DeviceEnrolment.swift`

**Interfaces:**
- Consumes: `MurmurAPIClient`, `DeviceRegistration`, `APIError` (Task 6).
- Produces: `KeychainStore.save(_:for:)`, `.read(_:)`, `.delete(_:)`; `DeviceEnrolment.enrol(name:bootstrapSecret:) async throws`, `.deviceKey: String?`

- [ ] **Step 1: Write the Keychain store**

`ios/MurmurNotes/Sync/KeychainStore.swift`:

```swift
import Foundation
import Security

/// The device key is a bearer credential: anyone holding it can read every capture. `UserDefaults`
/// is a plist in the app container, readable from a backup — so it goes in the Keychain, with
/// `kSecAttrAccessibleAfterFirstUnlock` so background sync still works with the phone locked.
enum KeychainStore {

    static func save(_ value: String, for account: String) throws {
        let data = Data(value.utf8)
        // Delete first: SecItemAdd fails with errSecDuplicateItem rather than overwriting.
        SecItemDelete(query(for: account) as CFDictionary)

        var attributes = query(for: account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            // The status code, never the value.
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func read(_ account: String) -> String? {
        var attributes = query(for: account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) {
        SecItemDelete(query(for: account) as CFDictionary)
    }

    private static func query(for account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.aariznanji.murmurnotes",
            kSecAttrAccount as String: account,
        ]
    }
}
```

- [ ] **Step 2: Write enrolment**

`ios/MurmurNotes/Sync/DeviceEnrolment.swift`:

```swift
import Foundation
import MurmurKit
import UIKit

/// Registers this iPhone with the backend once, and remembers the key.
enum DeviceEnrolment {

    static let baseURL = URL(string: "https://murmur-o3nawvgfs-aariz-2230s-projects.vercel.app")!
    private static let account = "device-key"

    static var deviceKey: String? { KeychainStore.read(account) }
    static var isEnrolled: Bool { deviceKey != nil }

    /// The bootstrap secret is typed by the user once, during setup, and is never stored — it
    /// gates registration only. Keeping it out of the Keychain means a stolen phone cannot be
    /// used to enrol further devices.
    static func enrol(name: String = UIDevice.current.name, bootstrapSecret: String) async throws {
        let registration = try await MurmurAPIClient.register(
            name: name, baseURL: baseURL, bootstrapSecret: bootstrapSecret
        )
        // Returned exactly once; if this write fails the key is gone for good, so it happens
        // before anything else can throw.
        try KeychainStore.save(registration.key, for: account)
    }

    static func signOut() {
        KeychainStore.delete(account)
    }
}
```

- [ ] **Step 3: Build and commit**

```bash
xcodebuild -project ios/MurmurNotes.xcodeproj -scheme MurmurNotes \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -20
git add ios/MurmurNotes/Sync/
git commit -m "feat(ios): device enrolment with Keychain-backed key storage"
```

---

### Task 11: The three screens

Library, Recording, Detail (§4). Thin views over the tested types.

**Files:**
- Create: `ios/MurmurNotes/Views/LibraryView.swift`
- Create: `ios/MurmurNotes/Views/RecordingView.swift`
- Create: `ios/MurmurNotes/Views/CaptureDetailView.swift`
- Create: `ios/MurmurNotes/Views/EnrolmentView.swift`
- Modify: `ios/MurmurNotes/MurmurNotesApp.swift`

**Interfaces:**
- Consumes: `AudioRecorderService` (Task 9), `DeviceEnrolment` (Task 10), `SyncQueue`, `MurmurAPIClient` (Tasks 6–7).
- Produces: the app's navigation.

- [ ] **Step 1: Recording screen**

`ios/MurmurNotes/Views/RecordingView.swift`:

```swift
import SwiftUI
import MurmurKit

struct RecordingView: View {
    @Bindable var recorder: AudioRecorderService
    let onStop: () -> Void

    var body: some View {
        VStack(spacing: 32) {
            Text(timeString(recorder.elapsed))
                .font(.system(size: 64, weight: .light, design: .rounded))
                .monospacedDigit()          // stops the layout jittering as digits change
                .contentTransition(.numericText())

            // A live meter is the only honest proof the microphone is working. A spinner is not.
            LevelMeter(level: recorder.level)
                .frame(height: 8)
                .padding(.horizontal, 40)

            if case .low(let seconds) = recorder.diskWarning {
                Label("About \(seconds / 60) minutes of space left", systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.orange)
            } else if case .critical(let seconds) = recorder.diskWarning {
                Label("Storage almost full — \(seconds / 60) minutes left", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }

            Spacer()

            HStack(spacing: 48) {
                Button {
                    recorder.addBookmark()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                } label: {
                    VStack {
                        Image(systemName: "bookmark.fill").font(.title)
                        Text("Bookmark").font(.caption)
                    }
                }
                .disabled(recorder.session?.state != .recording)

                Button(role: .destructive, action: onStop) {
                    VStack {
                        Image(systemName: "stop.circle.fill").font(.system(size: 56))
                        Text("Stop").font(.caption)
                    }
                }
            }
            .padding(.bottom, 48)
        }
        .padding()
        // The screen must not sleep mid-lecture — the recording survives it, but the user
        // watching the timer should not have to keep tapping.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func timeString(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(.tint)
                    .frame(width: proxy.size.width * CGFloat(level))
                    .animation(.linear(duration: 0.1), value: level)
            }
        }
    }
}
```

- [ ] **Step 2: Library screen**

`ios/MurmurNotes/Views/LibraryView.swift`:

```swift
import SwiftUI
import MurmurKit

struct LibraryView: View {
    @State private var recorder = AudioRecorderService()
    @State private var isRecording = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack {
                Spacer()
                Button {
                    do {
                        try recorder.start(type: .lecture, title: defaultTitle())
                        isRecording = true
                    } catch {
                        self.error = error.localizedDescription
                    }
                } label: {
                    Label("Record a lecture", systemImage: "record.circle")
                        .font(.title2)
                        .padding()
                }
                .buttonStyle(.borderedProminent)
                Spacer()
            }
            .navigationTitle("Library")
            .fullScreenCover(isPresented: $isRecording) {
                RecordingView(recorder: recorder) {
                    _ = recorder.stop()
                    isRecording = false
                }
            }
            .alert("Could not record", isPresented: .constant(error != nil)) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
    }

    private func defaultTitle() -> String {
        "Lecture — " + Date().formatted(date: .abbreviated, time: .shortened)
    }
}
```

- [ ] **Step 3: Detail and enrolment screens**

`ios/MurmurNotes/Views/CaptureDetailView.swift`:

```swift
import SwiftUI
import MurmurKit

struct CaptureDetailView: View {
    let payload: CapturePayload

    var body: some View {
        List {
            if !payload.bookmarks.isEmpty {
                Section("Bookmarks") {
                    ForEach(payload.bookmarks, id: \.atMs) { mark in
                        HStack {
                            Text(timeString(mark.atMs)).monospacedDigit().foregroundStyle(.secondary)
                            Text(mark.label ?? "Bookmark")
                        }
                    }
                }
            }
            Section("Transcript") {
                // Segment by segment rather than one wall of text, so a 90-minute lecture stays
                // navigable and the timeline is visible.
                ForEach(payload.transcript.segments, id: \.startMs) { segment in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(timeString(segment.startMs)).font(.caption).foregroundStyle(.secondary)
                        Text(segment.text)
                    }
                }
            }
        }
        .navigationTitle(payload.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func timeString(_ ms: Int) -> String {
        let total = ms / 1000
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
```

`ios/MurmurNotes/Views/EnrolmentView.swift`:

```swift
import SwiftUI

struct EnrolmentView: View {
    @State private var secret = ""
    @State private var isWorking = false
    @State private var error: String?
    let onEnrolled: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Text("Connect this iPhone").font(.title.bold())
            Text("Enter the setup secret from your Murmur backend. It is used once and never stored on this device.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)

            SecureField("Setup secret", text: $secret)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Button("Connect") {
                isWorking = true
                Task {
                    do {
                        try await DeviceEnrolment.enrol(bootstrapSecret: secret)
                        secret = ""     // out of memory as soon as it has served its purpose
                        onEnrolled()
                    } catch {
                        self.error = error.localizedDescription
                    }
                    isWorking = false
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(secret.isEmpty || isWorking)

            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(32)
    }
}
```

- [ ] **Step 4: Wire the root**

`ios/MurmurNotes/MurmurNotesApp.swift` — replace the body:

```swift
import SwiftUI
import MurmurKit

@main
struct MurmurNotesApp: App {
    @State private var isEnrolled = DeviceEnrolment.isEnrolled

    var body: some Scene {
        WindowGroup {
            if isEnrolled {
                LibraryView()
            } else {
                EnrolmentView { isEnrolled = true }
            }
        }
    }
}
```

- [ ] **Step 5: Build and commit**

```bash
xcodebuild -project ios/MurmurNotes.xcodeproj -scheme MurmurNotes \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -20
git add ios/MurmurNotes/Views/ ios/MurmurNotes/MurmurNotesApp.swift
git commit -m "feat(ios): library, recording, detail and enrolment screens"
```

---

### Task 12: End-to-end acceptance

The milestone from the design's build order: **record a lecture, read the transcript**. This is
the task that decides whether sub-project 3 is done, and it must be run on a real device — the
simulator has no Neural Engine, so Parakeet's timings there mean nothing.

**Files:**
- Create: `ios/MurmurNotes/Sync/CaptureCoordinator.swift`
- Modify: `ios/MurmurNotes/Views/LibraryView.swift`

**Interfaces:**
- Consumes: everything above.
- Produces: `CaptureCoordinator.finish(recording:session:title:) async` — decode → transcribe → enqueue → drain.

- [ ] **Step 1: Write the coordinator**

`ios/MurmurNotes/Sync/CaptureCoordinator.swift`:

```swift
import AVFoundation
import Foundation
import MurmurKit

/// Everything that happens after Stop: decode the file, transcribe it, queue the transcript.
///
/// Ordering is deliberate. The payload is enqueued to disk *before* any upload is attempted, so
/// killing the app between transcription and sync costs nothing.
@MainActor
final class CaptureCoordinator {

    static let shared = CaptureCoordinator()

    private lazy var queue: SyncQueue? = {
        guard let key = DeviceEnrolment.deviceKey else { return nil }
        return SyncQueue(
            directory: URL.documentsDirectory.appendingPathComponent("SyncQueue", isDirectory: true),
            client: MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        )
    }()

    private let transcriber = ParakeetTranscriber()

    func finish(
        recording url: URL,
        session: RecordingSession,
        title: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try await transcriber.prepare()

        let samples = try Self.decode(url)
        let chunked = ChunkedTranscriber(transcriber: transcriber)
        let transcript = try await chunked.transcribe(samples, progress: progress)

        let payload = CapturePayload(
            clientId: session.clientId,
            type: session.type,
            title: title,
            startedAt: session.startedAt,
            durationSeconds: session.durationSeconds,
            transcript: transcript,
            bookmarks: session.bookmarks
        )

        try await queue?.enqueue(payload)
        _ = await queue?.drain()
    }

    /// Read the AAC file back as 16 kHz mono Float32 — the format the model wants.
    private static func decode(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioFormat.sampleRate,
            channels: AVAudioChannelCount(AudioFormat.channelCount),
            interleaved: false
        ) else { throw TranscriptionError.engineFailed("could not build the target audio format") }

        let accumulator = SampleAccumulator(sampleRate: AudioFormat.sampleRate)
        accumulator.prepare(forSeconds: Double(file.length) / file.fileFormat.sampleRate + 1)

        guard let converter = AVAudioConverter(from: file.processingFormat, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16384),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 16384)
        else { throw TranscriptionError.engineFailed("could not build the audio converter") }

        // The converter's input block is typed `@Sendable` by the SDK even though it is invoked
        // synchronously on this thread, so a mutable local captured inside it is a data race as
        // far as the compiler is concerned. `Sources/MurmurCore/Audio/AudioRecorder.swift` hit
        // exactly this and solved it the same way: confine the state to an object.
        let feed = ConverterFeed()

        while true {
            try file.read(into: input)
            if input.frameLength == 0 { break }

            feed.pending = input
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                guard let next = feed.pending else {
                    status.pointee = .noDataNow
                    return nil
                }
                feed.pending = nil
                status.pointee = .haveData
                return next
            }
            if let error { throw TranscriptionError.engineFailed(error.localizedDescription) }
            if let channel = output.floatChannelData?[0], output.frameLength > 0 {
                accumulator.append(channel, count: Int(output.frameLength))
            }
        }

        return accumulator.takeSamples()
    }
}

/// Holds the buffer the converter's input block should hand over next.
///
/// Exists only so that state is not a mutable local captured by a `@Sendable` closure. Confined
/// to one synchronous decode loop on one thread, which is why `@unchecked` is honest here rather
/// than a shrug.
private final class ConverterFeed: @unchecked Sendable {
    var pending: AVAudioPCMBuffer?
}
```

- [ ] **Step 2: Call it from the stop handler**

In `LibraryView`, replace the `onStop` closure body:

```swift
RecordingView(recorder: recorder) {
    guard let url = recorder.stop(), let session = recorder.session else {
        isRecording = false
        return
    }
    isRecording = false
    Task {
        do {
            try await CaptureCoordinator.shared.finish(
                recording: url, session: session, title: defaultTitle()
            ) { _ in }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
```

- [ ] **Step 3: Acceptance test — run it for real**

On a **physical iPhone**, not the simulator:

1. Launch, enter the bootstrap secret, confirm enrolment succeeds.
2. Start a recording. **Lock the screen.** Speak for two minutes. Unlock — the timer must have kept counting.
3. Have someone call the phone mid-recording. Decline, keep talking. The recording must resume.
4. Tap **Bookmark** twice at moments you can remember.
5. Stop. Wait for transcription.
6. Verify from your Mac that it arrived:

```bash
curl -s "https://murmur-o3nawvgfs-aariz-2230s-projects.vercel.app/api/captures" \
  -H "authorization: Bearer $KEY" | python3 -m json.tool
```

Expected: one item, with the right title and a duration that **excludes** the phone call.

7. Fetch the detail and confirm the transcript and both bookmarks are present:

```bash
curl -s "https://murmur-o3nawvgfs-aariz-2230s-projects.vercel.app/api/captures/$ID" \
  -H "authorization: Bearer $KEY" | python3 -m json.tool
```

8. **Airplane mode test.** Turn airplane mode on, record one minute, stop, let it transcribe. The
   capture must sit in the queue. Turn airplane mode off. It must upload without being asked.

9. **Idempotency test.** Force-quit the app during step 8's upload and relaunch. The capture must
   still sync, and `GET /api/captures` must show it **once**.

Record the outcome of every step. Any failure is a finding, not something to patch quietly.

- [ ] **Step 4: Commit**

```bash
git add ios/MurmurNotes/Sync/CaptureCoordinator.swift ios/MurmurNotes/Views/LibraryView.swift
git commit -m "feat(ios): end-to-end capture, transcribe and sync"
```

---

## Acceptance criteria

Sub-project 3 is done when:

- `./Scripts/run-tests.sh` passes, including the ~55 new tests from Tasks 1–7.
- `xcodebuild -scheme MurmurKit -destination 'generic/platform=iOS' build` succeeds — the first
  time the package's iOS claim has ever been checked by a compiler.
- A lecture recorded on a physical iPhone survives screen lock and a phone call.
- Its transcript appears via `GET /api/captures/:id` with the right bookmarks.
- A capture recorded in airplane mode uploads by itself when connectivity returns.
- Force-quitting mid-upload does not duplicate or lose the capture.

## Known deviation from the spec — needs a decision

Design §4 says transcription "runs on stop, **as a background task** so the phone can be
pocketed." This plan runs it in the foreground instead, and that is a deliberate deviation rather
than an oversight.

The reasoning: Parakeet runs at roughly 50× real time on the Neural Engine, so a 90-minute
lecture transcribes in under two minutes. Asking the user to leave the app open for two minutes
is a much smaller cost than a `BGProcessingTask`, which the system schedules at *its*
convenience — sometimes hours later, sometimes only while charging — and which is materially
harder to test.

What makes deferring safe is that the queue is already durable: if the app is killed mid-way, the
audio file is on disk and nothing is lost; transcription simply restarts.

**If you want the spec honoured as written**, add a task registering a `BGProcessingTask` that
picks up any recording with audio on disk and no transcript. It is roughly one new file plus an
`Info.plist` entry, and it does not change anything in Tasks 1–11.

## Also deliberately out of scope

- **Note generation.** Sub-project 4 — see above.
- **Audio upload**, **transcript editing**, **sharing**, **search**.
