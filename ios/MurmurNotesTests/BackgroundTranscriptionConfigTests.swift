import XCTest

/// The parts of screen-off transcription that live in the app target and can be checked without a
/// phone: the background-task identifiers against `Info.plist`, and the Live Activity's content
/// staying decodable across the after-Stop change. (The state machine itself — checkpoints, resume,
/// expiration, pre-emption, offline — is in MurmurKit and tested by `LockedTranscriptionTests`.)
///
/// `TranscriptionTaskID.swift` and `RecordingActivityAttributes.swift` are compiled straight into
/// this bundle, as `RecordingToggle.swift` is: no host app, no MurmurKit.
final class BackgroundTranscriptionConfigTests: XCTestCase {

    private func infoPlist() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("MurmurNotes/Info.plist")
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try XCTUnwrap(plist as? [String: Any])
    }

    // MARK: - Info.plist

    /// An identifier missing from the plist makes `register` return false and `submit` throw
    /// `notPermitted` — which on a phone looks like nothing at all happening.
    func testEveryTaskIdentifierIsPermitted() throws {
        let permitted = try XCTUnwrap(infoPlist()["BGTaskSchedulerPermittedIdentifiers"] as? [String])
        XCTAssertEqual(Set(permitted), Set(TranscriptionTaskID.permitted))
    }

    func testBackgroundModesKeepAudioAndAddProcessing() throws {
        let modes = try XCTUnwrap(infoPlist()["UIBackgroundModes"] as? [String])
        XCTAssertTrue(modes.contains("audio"), "recording with the screen off depends on it")
        XCTAssertTrue(modes.contains("processing"), "background transcription tasks depend on it")
    }

    func testLiveActivitiesAreStillDeclared() throws {
        XCTAssertEqual(try infoPlist()["NSSupportsLiveActivities"] as? Bool, true)
    }

    // MARK: - Identifiers

    func testEachContinuedSubmissionFallsUnderTheWildcard() {
        let a = TranscriptionTaskID.continued()
        let b = TranscriptionTaskID.continued()
        XCTAssertNotEqual(a, b, "registering one identifier twice kills the app")
        XCTAssertTrue(a.hasPrefix(TranscriptionTaskID.continuedPrefix + "."))
        XCTAssertTrue(TranscriptionTaskID.continuedPermitted.hasSuffix(".*"))
    }

    func testTheResumeTaskIsNotInTheContinuedFamily() {
        XCTAssertFalse(TranscriptionTaskID.resume.hasPrefix(TranscriptionTaskID.continuedPrefix + "."))
        XCTAssertTrue(TranscriptionTaskID.resume.hasPrefix("com.aariznanji.murmurnotes."))
    }

    // MARK: - Live Activity content

    /// An activity encoded by the build before this one has no `headline` or `detail`. It must
    /// still decode, or an update after the app is upgraded mid-lecture would fail.
    func testAnActivityFromBeforeAfterStopStillDecodes() throws {
        let old = #"{"status":"recording","elapsedSeconds":61,"capturedAt":0,"marks":2}"#
        let state = try JSONDecoder().decode(
            RecordingActivityAttributes.ContentState.self, from: Data(old.utf8)
        )
        XCTAssertEqual(state.status, .recording)
        XCTAssertEqual(state.marks, 2)
        XCTAssertNil(state.headline)
        XCTAssertNil(state.detail)
    }

    func testTheAfterStopCardRoundTrips() throws {
        let state = RecordingActivityAttributes.ContentState(
            status: .afterStop, elapsedSeconds: 5_400, capturedAt: Date(timeIntervalSince1970: 0),
            marks: 3, headline: "Your recording", detail: "Saved · Transcribing on this iPhone"
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(RecordingActivityAttributes.ContentState.self, from: data)
        XCTAssertEqual(decoded, state)
        XCTAssertEqual(decoded.headline, "Your recording", "Private: never the lecture's name")
    }
}
