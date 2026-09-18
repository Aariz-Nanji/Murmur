import XCTest
@testable import MurmurKit

/// What a recording is called and where it is filed, decided before the microphone opens.
///
/// The dates are formatted against an explicitly named locale and time zone throughout. A test
/// that asserted on "17 Sep" while reading `.current` would be asserting on how the machine
/// running it happens to be configured, and would pass at a desk and fail on a build box for a
/// reason that has nothing to do with the code.
final class CapturePlanTests: XCTestCase {

    private static let britain = Locale(identifier: "en_GB")
    private static let utc = TimeZone(identifier: "UTC")!
    /// 17 September 2025, 14:30 UTC.
    private static let afternoon = Date(timeIntervalSince1970: 1_758_119_400)

    private func suggestion(folder: String?) -> String {
        CaptureNaming.suggestedTitle(
            folderName: folder, at: Self.afternoon, locale: Self.britain, timeZone: Self.utc
        )
    }

    // MARK: - The suggestion

    /// The example the feature was asked for, literally.
    func testARecordingInAFolderIsNamedForTheFolderAndTheDay() {
        XCTAssertEqual(suggestion(folder: "Physics"), "Physics — 17 Sep")
    }

    /// **The format outside a folder is unchanged, deliberately.** It is what the app has always
    /// produced, and a library where recordings made before and after an update are named
    /// differently has a visible seam through the middle of it for no reason the user can see.
    func testARecordingOutsideAFolderIsNamedExactlyAsItAlwaysWas() {
        let expected = "Lecture — " + Self.afternoon.formatted(
            Date.FormatStyle(
                date: .abbreviated, time: .shortened,
                locale: Self.britain, calendar: Calendar(identifier: .gregorian),
                timeZone: Self.utc
            )
        )

        XCTAssertEqual(suggestion(folder: nil), expected)
        // Not merely equal to itself: it has to carry the time, which the folder form drops.
        XCTAssertTrue(suggestion(folder: nil).hasPrefix("Lecture — "))
        XCTAssertNotEqual(suggestion(folder: nil), suggestion(folder: "Physics"))
    }

    /// A folder whose name is whitespace names the recording nothing at all, so it must not
    /// produce " — 17 Sep" — a title that looks like a bug and sorts like one.
    func testAFolderWithABlankNameFallsBackToTheGeneralForm() {
        XCTAssertEqual(suggestion(folder: "   "), suggestion(folder: nil))
        XCTAssertEqual(suggestion(folder: ""), suggestion(folder: nil))
    }

    func testTheFolderNameIsTrimmedRatherThanCarriedThroughWithItsPadding() {
        XCTAssertEqual(suggestion(folder: "  Physics  "), "Physics — 17 Sep")
    }

    // MARK: - The plan

    func testAPlanCarriesItsFolderThroughARename() throws {
        let plan = CapturePlan(title: "Physics — 17 Sep", filing: .folder("folder-physics"))

        let renamed = try plan.named("Waves and oscillations")

        XCTAssertEqual(renamed.title, "Waves and oscillations")
        XCTAssertEqual(renamed.filing, .folder("folder-physics"))
    }

    /// The name typed into the field goes through `CaptureUpdate.rename(to:)` — the same check a
    /// rename from the library goes through, and not a second copy of it. Trimming is part of
    /// that: " Lecture 4 " and "Lecture 4" must not end up as two different-looking rows.
    func testANameTypedIntoTheFieldIsTrimmedTheSameWayARenameIs() throws {
        let plan = try CapturePlan(title: "Lecture").named("  Waves  ")

        XCTAssertEqual(plan.title, "Waves")
    }

    /// A suggestion selected, deleted, and a space left behind is the case that actually happens
    /// with a pre-filled field — more so than with a rename, because the text starts selected and
    /// one keystroke wipes it. It must not become the recording's name.
    func testABlankNameIsRefusedRatherThanStored() {
        let plan = CapturePlan(title: "Physics — 17 Sep", filing: .folder("folder-physics"))

        XCTAssertThrowsError(try plan.named("   ")) { error in
            XCTAssertEqual(error as? CaptureEditError, .blankTitle)
        }
    }

    /// A plan made for a recording started from the library says nothing about filing. `.unfiled`
    /// would be a different request, and the wrong one.
    func testAPlanWithNoFolderSaysNothingAboutFiling() {
        XCTAssertEqual(CapturePlan(title: "Lecture").filing, .unchanged)
    }

    // MARK: - How a filing is written to disk

    /// The local representation, which is deliberately **not** the PATCH body.
    ///
    /// A round trip through the on-disk shape is what `QueuedCapture` depends on to carry a
    /// folder across a relaunch. The assertion about the keys is the one that matters: if this
    /// ever encodes as a bare `{"folderId": …}` it has become something that could be mistaken
    /// for the wire format, and the wire format's whole point is that an absent key is an
    /// instruction.
    func testAFilingRoundTripsThroughItsOnDiskShape() throws {
        for filing in [CaptureUpdate.Filing.unchanged, .unfiled, .folder("folder-physics")] {
            let data = try JSONEncoder().encode(filing)
            let decoded = try JSONDecoder().decode(CaptureUpdate.Filing.self, from: data)

            XCTAssertEqual(decoded, filing)

            let text = try XCTUnwrap(String(data: data, encoding: .utf8))
            XCTAssertTrue(text.contains("\"kind\""), "the on-disk shape must be discriminated: \(text)")
        }
    }

    /// The two encodings must stay apart. The PATCH body for "unchanged" is `{}` — the absence of
    /// the key *is* the instruction — and if the on-disk shape ever produced that too, one of
    /// them would eventually be used for the other.
    func testTheOnDiskShapeIsNotThePatchBody() throws {
        let onDisk = try XCTUnwrap(
            String(data: try JSONEncoder().encode(CaptureUpdate.Filing.unchanged), encoding: .utf8)
        )
        let onTheWire = try XCTUnwrap(
            String(data: try JSONEncoder().encode(CaptureUpdate(title: "x")), encoding: .utf8)
        )

        XCTAssertNotEqual(onDisk, onTheWire)
        XCTAssertFalse(onTheWire.contains("folderId"), "a rename still carries no folderId key")
        XCTAssertFalse(onTheWire.contains("kind"), "the wire format is untouched by the disk one")
    }

    /// A `folder` case with its id missing decodes as "say nothing" rather than throwing.
    /// Throwing fails the decode of the whole `QueuedCapture`, and the queue treats an item it
    /// cannot decode as an item that does not exist — so the strict reading of a corrupt byte
    /// loses the lecture, not just the folder.
    func testAFilingWithNoIdDegradesToSayingNothing() throws {
        let broken = Data(#"{"kind":"folder"}"#.utf8)

        let decoded = try JSONDecoder().decode(CaptureUpdate.Filing.self, from: broken)

        XCTAssertEqual(decoded, .unchanged)
    }
}
