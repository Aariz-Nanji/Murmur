import XCTest
@testable import MurmurKit

/// What can and cannot be tested here.
///
/// The home-screen menu itself is UIKit — `UIApplication.shared.shortcutItems`, a
/// `UIApplicationShortcutItem` per row — and neither runner in this suite can link UIKit. What is
/// testable, and what the iOS side has therefore been reduced to a handful of lines around, is
/// every decision the feature makes: which folders get one of the three slots, in what order, and
/// what a tapped item means when it comes back.
final class QuickActionTests: XCTestCase {

    private static let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    private func folder(_ id: String, _ name: String, count: Int = 0) -> Folder {
        Folder(
            id: id, name: name, captureCount: count,
            createdAt: Self.epoch, updatedAt: Self.epoch
        )
    }

    // MARK: - Which folders make the cut

    /// Three, not four. iOS draws at most four items and does not scroll; "Record now" is static
    /// in `Info.plist` and spends one of them. A fourth folder here would simply never be drawn,
    /// which is a bug nobody can see.
    func testNoMoreThanThreeFoldersAreOffered() {
        let folders = (1...10).map { folder("f\($0)", "Folder \($0)", count: $0) }

        let chosen = FolderShortcuts.choose(from: folders, recentlyUsed: [])

        XCTAssertEqual(chosen.count, 3)
    }

    /// Where a phone with no history starts. `captureCount` is a poor guess at where the *next*
    /// recording goes — it favours the module that has finished — but it is the best of the two
    /// the server offers, and it is only the starting point.
    func testWithNoHistoryTheBiggestFoldersAreOffered() {
        let folders = [
            folder("small", "Optics", count: 1),
            folder("big", "Thermodynamics", count: 30),
            folder("middle", "Waves", count: 9),
        ]

        let chosen = FolderShortcuts.choose(from: folders, recentlyUsed: [])

        XCTAssertEqual(chosen.map(\.folderId), ["big", "middle", "small"])
    }

    /// **The ordering that matters.** A folder made five seconds ago for the lecture about to
    /// start has a `captureCount` of zero and would never be drawn, which is precisely the moment
    /// this feature exists for. One recording into it puts it first.
    func testAFolderThisPhoneRecordedIntoBeatsABiggerOne() {
        let folders = [
            folder("term-archive", "Michaelmas", count: 40),
            folder("this-week", "Week 7", count: 0),
        ]

        let chosen = FolderShortcuts.choose(from: folders, recentlyUsed: ["this-week"])

        XCTAssertEqual(chosen.map(\.folderId), ["this-week", "term-archive"])
    }

    /// History is in order, most recent first, and the order is kept.
    func testTheMostRecentlyUsedFolderIsFirst() {
        let folders = [folder("a", "A"), folder("b", "B"), folder("c", "C")]

        let chosen = FolderShortcuts.choose(from: folders, recentlyUsed: ["c", "a", "b"])

        XCTAssertEqual(chosen.map(\.folderId), ["c", "a", "b"])
    }

    /// A folder deleted on another device is an ordinary thing, not an error. Ignoring the id
    /// rather than leaving a gap is what keeps the menu full.
    func testHistoryNamingAFolderThatNoLongerExistsIsIgnored() {
        let folders = [folder("alive", "Still here", count: 2)]

        let chosen = FolderShortcuts.choose(from: folders, recentlyUsed: ["deleted", "alive"])

        XCTAssertEqual(chosen.map(\.folderId), ["alive"])
    }

    /// The menu is muscle memory. Two folders with the same count must not swap places between
    /// launches, which is what an unstable sort over equal keys would do.
    func testTheOrderIsStableForFoldersThatTieOnCount() {
        let folders = [
            folder("z", "Zoology", count: 5),
            folder("a", "Anatomy", count: 5),
            folder("m", "Microbiology", count: 5),
        ]

        let first = FolderShortcuts.choose(from: folders, recentlyUsed: [])
        let second = FolderShortcuts.choose(from: folders.reversed(), recentlyUsed: [])

        XCTAssertEqual(first.map(\.folderId), ["a", "m", "z"])
        XCTAssertEqual(first, second, "the same folders in a different order must draw the same menu")
    }

    /// A folder must not appear twice because its id is in the history twice.
    func testAFolderIsOfferedOnlyOnceEvenIfTheHistoryRepeatsIt() {
        let folders = [folder("a", "A"), folder("b", "B")]

        let chosen = FolderShortcuts.choose(from: folders, recentlyUsed: ["a", "a", "a"])

        XCTAssertEqual(chosen.map(\.folderId), ["a", "b"])
    }

    func testNoFoldersMeansNoDynamicItems() {
        XCTAssertTrue(FolderShortcuts.choose(from: [], recentlyUsed: ["ghost"]).isEmpty)
    }

    // MARK: - What a tapped item means

    func testTheFolderItemCarriesItsFolderIntoTheRecording() {
        let intent = RecordingIntent(
            shortcutType: RecordingIntent.folderType,
            userInfo: [RecordingIntent.folderIdKey: "folder-physics"]
        )

        XCTAssertEqual(intent, .recordInto(folderId: "folder-physics"))
        XCTAssertEqual(intent?.filing, .folder("folder-physics"))
    }

    /// `.unchanged`, never `.unfiled`. They are different requests and only one of them is true:
    /// a capture the server has just been told about is unfiled already, and asking to unfile it
    /// is an instruction that would take a recording *out* of a folder if it were ever applied to
    /// one that had been filed in the meantime.
    func testRecordNowSaysNothingAboutFilingRatherThanSayingUnfiled() {
        let intent = RecordingIntent(shortcutType: RecordingIntent.recordNowType, userInfo: [:])

        XCTAssertEqual(intent, .recordNow)
        XCTAssertEqual(intent?.filing, .unchanged)
        XCTAssertNotEqual(intent?.filing, .unfiled)
    }

    /// iOS keeps the dynamic items it was last given, across an app downgrade included. An item
    /// this build cannot read must do nothing rather than start an unfiled recording: the user
    /// tapped a folder, and a recording filed nowhere is the one outcome that looks like it
    /// worked and did not.
    func testAnItemThisBuildDoesNotUnderstandIsRefusedRatherThanGuessed() {
        XCTAssertNil(RecordingIntent(shortcutType: "com.example.whatever", userInfo: [:]))
    }

    /// The same reasoning for a folder item that lost its id — an empty string is not a folder,
    /// and `?folderId=` is the value the server answers `400 invalid_folder_id` to.
    func testAFolderItemWithNoUsableIdIsRefused() {
        XCTAssertNil(RecordingIntent(shortcutType: RecordingIntent.folderType, userInfo: [:]))
        XCTAssertNil(RecordingIntent(
            shortcutType: RecordingIntent.folderType,
            userInfo: [RecordingIntent.folderIdKey: ""]
        ))
    }

    /// The static item's type string is written out in `Info.plist`, where no compiler checks it,
    /// and matched against `RecordingIntent.recordNowType` here. **The plist is actually read**,
    /// rather than the constant being compared to a literal copy of itself: a typo on the plist
    /// side is the failure this is for, and asserting against a literal would pass straight
    /// through it. The symptom in the wild is a menu item that launches the app and does nothing
    /// at all, with nothing logged.
    ///
    /// The file is found by walking *up* from this source file until a directory holding
    /// `ios/MurmurNotes/Info.plist` turns up, rather than by counting path components. Counting
    /// was tried and was wrong: the bundled harness compiles copies of these files from
    /// `build/tests/` and passes them to `swiftc` as relative paths, so `#filePath` is relative
    /// there and absolute under `swift test`, and a fixed number of components cannot be right
    /// for both. Missing is a failure and not a skip — a test that quietly does nothing when it
    /// cannot find its subject is the same as no test.
    func testTheStaticItemTypeMatchesWhatInfoPlistDeclares() throws {
        let plist = try XCTUnwrap(
            Self.findUpwards("ios/MurmurNotes/Info.plist", from: #filePath),
            "could not find ios/MurmurNotes/Info.plist above \(#filePath)"
        )

        let data = try Data(contentsOf: plist)
        let parsed = try PropertyListSerialization.propertyList(from: data, format: nil)
        let root0 = try XCTUnwrap(parsed as? [String: Any])
        let items = try XCTUnwrap(
            root0["UIApplicationShortcutItems"] as? [[String: Any]],
            "Info.plist declares no static quick action, so a fresh install has an empty menu"
        )

        let types = items.compactMap { $0["UIApplicationShortcutItemType"] as? String }
        XCTAssertEqual(
            types, [RecordingIntent.recordNowType],
            """
            Info.plist's static quick actions and RecordingIntent have drifted. Exactly one \
            static item is expected: the menu holds four, and the other three are folders \
            published at runtime.
            """
        )
    }

    /// The nearest ancestor of `start` that contains `relative`, or nil.
    ///
    /// Bounded by the walk reaching the filesystem root, which `deletingLastPathComponent` stops
    /// making progress at — hence the explicit comparison rather than a `while true`.
    private static func findUpwards(_ relative: String, from start: String) -> URL? {
        var directory = URL(fileURLWithPath: start).standardizedFileURL.deletingLastPathComponent()
        while true {
            let candidate = directory.appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            let parent = directory.deletingLastPathComponent().standardizedFileURL
            if parent.path == directory.path { return nil }
            directory = parent
        }
    }

    // MARK: - The history the ordering is built on

    func testUsingAFolderPutsItAtTheFront() {
        XCTAssertEqual(MurmurPreferences.promoting("c", in: ["a", "b"]), ["c", "a", "b"])
    }

    func testUsingTheSameFolderTwiceDoesNotListItTwice() {
        XCTAssertEqual(MurmurPreferences.promoting("a", in: ["a", "b"]), ["a", "b"])
        XCTAssertEqual(MurmurPreferences.promoting("b", in: ["a", "b"]), ["b", "a"])
    }

    /// Bounded, so the list does not grow for the life of the install to draw the same three
    /// items. Longer than the menu on purpose — see `recentFolderLimit`.
    func testTheHistoryIsBoundedAndKeepsTheNewest() {
        let long = (1...20).map { "f\($0)" }

        let promoted = MurmurPreferences.promoting("new", in: long)

        XCTAssertEqual(promoted.count, MurmurPreferences.recentFolderLimit)
        XCTAssertEqual(promoted.first, "new")
        XCTAssertGreaterThan(MurmurPreferences.recentFolderLimit, FolderShortcuts.limit)
    }

    // MARK: - The setting, as it is actually stored

    /// A suite of its own, torn down at the end of the test.
    ///
    /// Both runners here are plain macOS binaries sharing one defaults domain with each other and
    /// with whatever else is on the machine, so a test that wrote to `.standard` would leak into
    /// the next one and into the developer's own preferences. A closure rather than a
    /// `setUp`/`addTeardownBlock` pair because the bundled harness has neither.
    private func withScratchDefaults(_ body: (UserDefaults) -> Void) {
        let name = "murmur-tests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            XCTFail("could not make a private defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }

    /// Off out of the box. Tapping Record and being recording is a reflex the user already has,
    /// and an update that puts a text field in front of it without being asked changes that
    /// gesture on the morning of a lecture.
    func testAskingForANameIsOffUntilItIsTurnedOn() {
        withScratchDefaults { defaults in
            XCTAssertFalse(MurmurPreferences.asksForNameBeforeRecording(in: defaults))
        }
    }

    func testTheSettingRoundTripsBothWays() {
        withScratchDefaults { defaults in
            MurmurPreferences.setAsksForNameBeforeRecording(true, in: defaults)
            XCTAssertTrue(MurmurPreferences.asksForNameBeforeRecording(in: defaults))

            // Turning it back off has to *store* false rather than clearing the key, or a later
            // change of default would silently turn it on again under someone who switched it
            // off on purpose.
            MurmurPreferences.setAsksForNameBeforeRecording(false, in: defaults)
            XCTAssertFalse(MurmurPreferences.asksForNameBeforeRecording(in: defaults))
            XCTAssertNotNil(defaults.object(forKey: MurmurPreferences.asksForNameKey))
        }
    }

    func testFolderHistoryIsRememberedAcrossReads() {
        withScratchDefaults { defaults in
            MurmurPreferences.noteFolderUsed("folder-physics", in: defaults)
            MurmurPreferences.noteFolderUsed("folder-bio", in: defaults)

            XCTAssertEqual(
                MurmurPreferences.recentFolderIds(in: defaults), ["folder-bio", "folder-physics"]
            )
        }
    }

    /// Something else having written a different type under the key must degrade the menu, not
    /// crash the launch that draws it.
    func testACorruptHistoryReadsAsNoHistory() {
        withScratchDefaults { defaults in
            defaults.set(42, forKey: MurmurPreferences.recentFolderIdsKey)

            XCTAssertEqual(MurmurPreferences.recentFolderIds(in: defaults), [])
        }
    }
}
