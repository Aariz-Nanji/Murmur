import XCTest
@testable import MurmurKit

/// User decision: privacy copy describes current behaviour, promises nothing, and is never false.
final class PrivacyCopyTests: XCTestCase {

    private func repoFile(_ relative: String) throws -> String {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<6 {
            let candidate = dir.appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return try String(contentsOf: candidate, encoding: .utf8)
            }
            dir.deleteLastPathComponent()
        }
        return try String(
            contentsOf: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent(relative),
            encoding: .utf8
        )
    }

    private func assertNoPromise(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        for phrase in PrivacyCopy.bannedPhrases {
            XCTAssertFalse(text.lowercased().contains(phrase), "“\(phrase)” in: \(text)", file: file, line: line)
        }
    }

    func testAppCopyMakesNoPromise() {
        for device in [WaitingSectionText.Device.mac, .phone] {
            assertNoPromise(PrivacyCopy.statusLine(on: device))
            assertNoPromise(PrivacyCopy.whereItGoes(on: device))
        }
    }

    func testWhereItGoesNamesTheTranscriptAndTheDevice() {
        let mac = PrivacyCopy.whereItGoes(on: .mac)
        XCTAssertTrue(mac.contains("this Mac"))
        XCTAssertTrue(mac.contains("transcript"))
    }

    func testTheBannedPhrasesCoverThePromisesTheBoardsOnceMade() {
        for promise in ["Audio never leaves this Mac", "Never uploaded", "Nothing leaves your device"] {
            XCTAssertTrue(
                PrivacyCopy.bannedPhrases.contains { promise.lowercased().contains($0) }, promise
            )
        }
    }

    /// The Mac's microphone prompt is the first privacy sentence a user reads. It says what the
    /// microphone is used for and where speech is transcribed today, and promises nothing.
    func testMacPermissionStringMakesNoPromise() throws {
        let plist = try repoFile("Resources/Info.plist")
        assertNoPromise(plist)
        XCTAssertFalse(plist.lowercased().contains("stays on"), "“stays on” reads as a promise")
        XCTAssertTrue(
            plist.contains("Start recording"),
            "the manual start is one of the two ways a class is recorded"
        )
    }
}
