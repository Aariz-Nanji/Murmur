import XCTest
@testable import MurmurKit

final class SubjectSectionDecodingTests: XCTestCase {

    private func record(_ item: SubjectItem) throws -> [SubjectField] {
        guard case .record(let fields) = item else {
            XCTFail("expected a record, got \(item)")
            return []
        }
        return fields
    }

    private func sections(_ json: String) throws -> NoteSections {
        try JSONDecoder().decode(NoteSections.self, from: Data(json.utf8))
    }

    /// A science note. None of these four keys exist as typed fields, and before this they decoded
    /// to nothing at all — the lecture's equations were fetched, stored, and silently dropped.
    func testAScienceNoteKeepsItsSubjectSections() throws {
        let note = try sections("""
        {"summary":"Balancing equations.",
         "equations":[{"name":"Conservation of mass","equation":"mass in = mass out"}],
         "misconceptions":[{"claim":"Change subscripts to balance","correction":"Change coefficients"}]}
        """)
        XCTAssertEqual(note.summary, "Balancing equations.")
        XCTAssertEqual(note.subjectSections.map(\.key).sorted(), ["equations", "misconceptions"])

        let equations = try XCTUnwrap(note.subjectSections.first { $0.key == "equations" })
        XCTAssertEqual(equations.items.count, 1)
        let fields = try record(equations.items[0])
        XCTAssertEqual(fields.map(\.label), ["name", "equation"])
        XCTAssertEqual(fields.map(\.value), ["Conservation of mass", "mass in = mass out"])
    }

    /// The six typed fields must never also appear as generic sections, or a science note would
    /// draw its definitions twice — once typed, once generic.
    func testTypedFieldsAreNotSweptIntoTheGenericPath() throws {
        let note = try sections("""
        {"summary":"s","keyPoints":["a"],
         "definitions":[{"term":"Mole","definition":"6.022e23 particles"}],
         "examQuestions":[{"question":"q","answer":"a"}],
         "equations":[{"name":"n","equation":"e"}]}
        """)
        XCTAssertEqual(note.definitions?.count, 1)
        XCTAssertEqual(note.examQuestions?.count, 1)
        XCTAssertEqual(note.subjectSections.map(\.key), ["equations"])
    }

    /// Every note written before this shipped. Nothing about its decoding may change.
    func testAGenericNoteDecodesExactlyAsBefore() throws {
        let note = try sections("""
        {"summary":"s","keyPoints":["a","b"],
         "outline":[{"heading":"h","points":["p"],"startMs":0}],
         "actionItems":[{"text":"t","owner":null,"dueDate":null}]}
        """)
        XCTAssertEqual(note.keyPoints, ["a", "b"])
        XCTAssertEqual(note.outline?.count, 1)
        XCTAssertEqual(note.actionItems?.count, 1)
        XCTAssertTrue(note.subjectSections.isEmpty)
    }

    /// A seventh subject the server adds without a client release. It must arrive, not vanish.
    func testAnEntirelyUnknownSectionStillArrives() throws {
        let note = try sections("""
        {"summary":"s","sightReadingDrills":[{"piece":"Bach","bars":"1-8"}]}
        """)
        XCTAssertEqual(note.subjectSections.map(\.key), ["sightReadingDrills"])
    }

    /// Malformed shapes are skipped rather than crashing the whole note. A section the server got
    /// wrong must not cost the user the rest of their lecture.
    func testAMalformedSectionIsSkippedAndTheRestSurvives() throws {
        let note = try sections("""
        {"summary":"s","results":"not an array","equations":[{"name":"n","equation":"e"}]}
        """)
        XCTAssertEqual(note.subjectSections.map(\.key), ["equations"])
        XCTAssertEqual(note.summary, "s")
    }

    /// Numbers and booleans in a record are rendered as text rather than dropped.
    func testScalarValuesBecomeStrings() throws {
        let note = try sections("""
        {"summary":"s","complexity":[{"of":"insert","time":3,"why":true}]}
        """)
        let item = try record(XCTUnwrap(note.subjectSections.first?.items.first))
        XCTAssertEqual(item.first { $0.label == "time" }?.value, "3")
        XCTAssertEqual(item.first { $0.label == "why" }?.value, "true")
    }

    /// An empty array is not a section. Drawing it would be a heading with nothing under it.
    func testAnEmptySectionIsDropped() throws {
        let note = try sections(#"{"summary":"s","results":[]}"#)
        XCTAssertTrue(note.subjectSections.isEmpty)
    }

    /// The server's string-array fields — `steps`, `positions`, `evidence`, `curves` — sit inside
    /// records. Dropping them would keep a worked example's problem and answer and lose its working.
    func testAStringArrayInsideARecordBecomesLines() throws {
        let note = try sections("""
        {"summary":"s","workedExamples":[{"problem":"2x=4","steps":["2x=4","x=2"],"answer":"2"}]}
        """)
        let item = try record(XCTUnwrap(note.subjectSections.first?.items.first))
        XCTAssertEqual(item.map(\.label), ["problem", "steps", "answer"])
        XCTAssertEqual(item.first { $0.label == "steps" }?.value, "2x=4\nx=2")
    }

    /// `themes` and `watchOut` are lists of bare strings, not records. They must arrive too.
    func testABareStringListIsKept() throws {
        let note = try sections("""
        {"summary":"s","themes":["Ambition","Guilt"],"watchOut":["Check the domain"]}
        """)
        XCTAssertEqual(note.subjectSections.map(\.key).sorted(), ["themes", "watchOut"])
        let themes = try XCTUnwrap(note.subjectSections.first { $0.key == "themes" })
        XCTAssertEqual(themes.items, [.text("Ambition"), .text("Guilt")])
    }

    /// The detail screen shows an empty state when `isEmpty`. A science note with only subject
    /// sections must not read as empty.
    func testSubjectSectionsMakeANoteNonEmpty() throws {
        let note = try sections(#"{"equations":[{"name":"n","equation":"e"}]}"#)
        XCTAssertFalse(note.isEmpty)
        XCTAssertTrue(try sections("{}").isEmpty)
    }

    /// `NoteSections` is `Codable`, so encoding must not silently emit a shape that decodes to
    /// something different.
    func testEncodingRoundTrips() throws {
        let original = try sections("""
        {"summary":"s","keyPoints":["a"],"equations":[{"name":"n","equation":"e"}],"themes":["T"],
         "workedExamples":[{"problem":"2x=4","steps":["2x=4","x=2"],"answer":"2"}]}
        """)
        let again = try JSONDecoder().decode(
            NoteSections.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(again, original)
    }
}
