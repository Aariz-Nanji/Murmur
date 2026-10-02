import XCTest
@testable import MurmurKit

final class FolderSubjectTests: XCTestCase {

    /// The wire values must match the Postgres `folder_subject` enum exactly. A value outside this
    /// set is rejected by the database, not merely by validation, so a typo here is a 500 rather
    /// than a wrong label.
    func testRawValuesMatchTheServerEnum() {
        XCTAssertEqual(
            Set(FolderSubject.allCases.map(\.rawValue)),
            ["maths", "science", "history", "english", "economics", "computer_science"]
        )
    }

    func testComputerScienceKeepsItsUnderscoreOnTheWire() {
        XCTAssertEqual(FolderSubject.computerScience.rawValue, "computer_science")
        XCTAssertEqual(FolderSubject(rawValue: "computer_science"), .computerScience)
    }

    /// Drawn in a picker, so every case needs words a person would use.
    func testEveryCaseHasADisplayName() {
        for subject in FolderSubject.allCases {
            XCTAssertFalse(subject.displayName.isEmpty, subject.rawValue)
            XCTAssertFalse(subject.displayName.contains("_"), subject.rawValue)
        }
        XCTAssertEqual(FolderSubject.computerScience.displayName, "Computer science")
    }

    /// Absent means "no subject", which is what every folder said before this shipped.
    func testAFolderWithoutASubjectDecodes() throws {
        let json = Data("""
        {"id":"f1","name":"Science","captureCount":0,
         "createdAt":"2026-10-02T09:00:00Z","updatedAt":"2026-10-02T09:00:00Z"}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folder = try decoder.decode(Folder.self, from: json)
        XCTAssertNil(folder.subject)
    }

    func testAFolderWithASubjectDecodesIt() throws {
        let json = Data("""
        {"id":"f1","name":"Science","subject":"science","captureCount":0,
         "createdAt":"2026-10-02T09:00:00Z","updatedAt":"2026-10-02T09:00:00Z"}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(Folder.self, from: json).subject, .science)
    }
}
