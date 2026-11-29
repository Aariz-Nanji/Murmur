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

    // MARK: - LectureNoteShape

    /// Copied by hand from `SUBJECT_TEMPLATES` and the general branch of `noteSchemaFor`.
    func testSubjectKeysMatchTheServerTemplates() {
        XCTAssertEqual(LectureNoteShape.subjectKeys(for: nil), ["keyPoints", "definitions", "examQuestions"])
        XCTAssertEqual(LectureNoteShape.subjectKeys(for: .maths), ["results", "workedExamples", "watchOut", "examQuestions"])
        XCTAssertEqual(LectureNoteShape.subjectKeys(for: .science), ["equations", "definitions", "workedExamples", "misconceptions"])
        XCTAssertEqual(LectureNoteShape.subjectKeys(for: .history), ["chronology", "causeEffect", "interpretations", "figures"])
        XCTAssertEqual(LectureNoteShape.subjectKeys(for: .english), ["quotations", "themes", "techniques", "essayAngles"])
        XCTAssertEqual(LectureNoteShape.subjectKeys(for: .economics), ["diagrams", "definitions", "reasoningChains", "realExamples"])
        XCTAssertEqual(LectureNoteShape.subjectKeys(for: .computerScience), ["algorithms", "codeSnippets", "complexity", "tradeOffs"])
    }

    /// Every key the preview names has written words, so no derived heading reaches the editor.
    func testEveryShapeKeyHasAWrittenHeading() {
        for subject in [nil] + FolderSubject.allCases.map(Optional.some) {
            for key in LectureNoteShape.sectionKeys(for: subject) {
                XCTAssertTrue(SectionCatalogue.isKnown(key), "\(key) for \(subject?.rawValue ?? "none")")
            }
        }
    }

    /// Spine first, the subject's sections in reading order, and what was set.
    func testSectionKeysAreInReadingOrder() {
        XCTAssertEqual(
            LectureNoteShape.sectionKeys(for: .science),
            ["summary", "outline", "actionItems", "equations", "definitions", "workedExamples", "misconceptions"]
        )
        XCTAssertEqual(
            LectureNoteShape.sectionKeys(for: nil),
            ["summary", "keyPoints", "outline", "actionItems", "definitions", "examQuestions"]
        )
    }

    func testSubjectPhraseReadsAsOneSentence() {
        XCTAssertEqual(
            LectureNoteShape.subjectPhrase(for: .science),
            "Equations, definitions, worked examples and misconceptions"
        )
        XCTAssertEqual(
            LectureNoteShape.subjectPhrase(for: nil),
            "Key points, definitions and practice questions"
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

    /// Encoding a folder whose subject is nil writes no `subject` key. This is the
    /// absent-vs-null guarantee: a nil subject encodes to absence, not `null`.
    func testEncodingNilSubjectWritesNoKey() throws {
        let folder = Folder(
            id: "f1",
            name: "Science",
            subject: nil,
            captureCount: 0,
            createdAt: Date(timeIntervalSince1970: 1727856000),
            updatedAt: Date(timeIntervalSince1970: 1727856000)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(folder)
        let json = String(data: encoded, encoding: .utf8)!
        XCTAssertFalse(json.contains("\"subject\""), "Encoded JSON should not contain subject key when nil")
    }

    /// A `"subject": null` in the JSON decodes to nil.
    func testNullSubjectDecodesAsNil() throws {
        let json = Data("""
        {"id":"f1","name":"Science","subject":null,"captureCount":0,
         "createdAt":"2026-10-02T09:00:00Z","updatedAt":"2026-10-02T09:00:00Z"}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folder = try decoder.decode(Folder.self, from: json)
        XCTAssertNil(folder.subject)
    }

    /// An unknown subject value should decode gracefully: the folder decodes with
    /// subject as nil, and the rest of the folder is intact. This graceful degradation
    /// prevents the entire folder list from vanishing if the backend gains a new subject
    /// this app doesn't know about yet.
    func testUnknownSubjectDecodesGracefullyWithFolderIntact() throws {
        let json = Data("""
        {"id":"f1","name":"Science","subject":"astrophysics","captureCount":5,
         "createdAt":"2026-10-02T09:00:00Z","updatedAt":"2026-10-02T09:00:00Z"}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folder = try decoder.decode(Folder.self, from: json)
        XCTAssertNil(folder.subject)
        XCTAssertEqual(folder.id, "f1")
        XCTAssertEqual(folder.name, "Science")
        XCTAssertEqual(folder.captureCount, 5)
    }

    /// A folder with a subject round-trips through encode then decode.
    func testFolderWithSubjectRoundTrips() throws {
        let original = Folder(
            id: "f2",
            name: "Economics",
            subject: .economics,
            captureCount: 10,
            createdAt: Date(timeIntervalSince1970: 1727856000),
            updatedAt: Date(timeIntervalSince1970: 1727856000)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(original)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Folder.self, from: encoded)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.name, original.name)
        XCTAssertEqual(decoded.subject, original.subject)
        XCTAssertEqual(decoded.captureCount, original.captureCount)
    }
}
