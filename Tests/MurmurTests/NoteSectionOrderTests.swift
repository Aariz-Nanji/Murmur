import XCTest
@testable import MurmurKit

/// `NoteSections.inReadingOrder` — the order the note screen draws its sections in.
///
/// This is the half of the note screen a test can reach. There is no iOS test target, so anything
/// decided inside the SwiftUI view is decided unchecked; the bug these tests pin existed because
/// the view drew all six typed sections and then all the generic ones, ignoring the catalogue.
final class NoteSectionOrderTests: XCTestCase {

    private func order(_ json: String) throws -> [String] {
        try JSONDecoder()
            .decode(NoteSections.self, from: Data(json.utf8))
            .inReadingOrder
            .map(\.key)
    }

    /// The flagship case, and the regression this exists for: a maths note's practice questions
    /// used to be drawn *above* the worked examples they test.
    func testAMathsNotePutsItsQuestionsAfterTheMaterialTheyTest() throws {
        XCTAssertEqual(
            try order("""
            {"summary":"Integration by parts.",
             "outline":[{"heading":"h","points":["p"]}],
             "examQuestions":[{"question":"q","answer":"a"}],
             "results":[{"name":"n","statement":"s"}],
             "workedExamples":[{"problem":"p","answer":"a"}],
             "watchOut":["Sign errors"]}
            """),
            ["summary", "outline", "results", "workedExamples", "watchOut", "examQuestions"]
        )
    }

    /// A science note names its symbols before it defines its terms, which is the order the
    /// catalogue states and the order the renderer used to invert.
    func testAScienceNotePutsEquationsBeforeDefinitions() throws {
        XCTAssertEqual(
            try order("""
            {"definitions":[{"term":"Mole","definition":"d"}],
             "equations":[{"name":"n","equation":"e"}]}
            """),
            ["equations", "definitions"]
        )
    }

    /// The four that describe the recording as a whole lead, however much subject material the
    /// lecture produced — they are first in the catalogue for that reason.
    func testTheNarrativeSectionsLead() throws {
        XCTAssertEqual(
            try order("""
            {"results":[{"name":"n","statement":"s"}],
             "actionItems":[{"text":"t"}],
             "keyPoints":["a"],
             "outline":[{"heading":"h","points":["p"]}],
             "summary":"s"}
            """),
            ["summary", "keyPoints", "outline", "actionItems", "results"]
        )
    }

    /// A key this build has never heard of still reaches the reader, and reads last because the
    /// catalogue has no opinion about where it belongs — not because it matters least.
    func testAnUnknownSectionReadsLastRatherThanNotAtAll() throws {
        XCTAssertEqual(
            try order("""
            {"practicals":[{"apparatus":"Bunsen burner","method":"m","result":"r"}],
             "examQuestions":[{"question":"q","answer":"a"}],
             "equations":[{"name":"n","equation":"e"}]}
            """),
            ["equations", "examQuestions", "practicals"]
        )
    }

    /// Two unknown keys sort alphabetically rather than by dictionary iteration, so the screen
    /// does not reshuffle itself between two reads of the same note.
    func testUnknownSectionsAreOrderedStably() throws {
        let json = """
        {"zebras":[{"a":"1"}],"aardvarks":[{"a":"1"}],"practicals":[{"a":"1"}]}
        """
        XCTAssertEqual(try order(json), ["aardvarks", "practicals", "zebras"])
        XCTAssertEqual(try order(json), ["aardvarks", "practicals", "zebras"])
    }

    /// A section with nothing in it is left out here rather than ordered and then skipped by the
    /// view, which is what lets `isEmpty` ask this one question instead of repeating the list.
    func testEmptySectionsAreLeftOut() throws {
        XCTAssertEqual(
            try order("""
            {"summary":"s","keyPoints":[],"outline":[],"actionItems":[],
             "definitions":[],"examQuestions":[]}
            """),
            ["summary"]
        )
    }

    func testANoteWithNothingInItOrdersNothingAndReadsAsEmpty() throws {
        let note = try JSONDecoder().decode(NoteSections.self, from: Data("{}".utf8))
        XCTAssertTrue(note.inReadingOrder.isEmpty)
        XCTAssertTrue(note.isEmpty)
    }

    /// `isEmpty` and the drawn list are the same question asked twice; a note with only a subject
    /// section is the case a renderer that checked only the typed fields would call empty.
    func testANoteWithOnlySubjectSectionsIsNotEmpty() throws {
        let note = try JSONDecoder().decode(
            NoteSections.self,
            from: Data("""
            {"themes":["Isolation","Duty"]}
            """.utf8)
        )
        XCTAssertFalse(note.isEmpty)
        XCTAssertEqual(note.inReadingOrder.map(\.key), ["themes"])
    }

    /// Every typed section is in the catalogue. Without this the ordering silently degrades: a
    /// typed key the table does not name sorts to `Int.max` and lands after the exam questions,
    /// which is the shape of the bug these tests were written for.
    func testEveryTypedSectionHasACataloguePosition() throws {
        let note = try JSONDecoder().decode(
            NoteSections.self,
            from: Data("""
            {"summary":"s","keyPoints":["a"],
             "outline":[{"heading":"h","points":["p"]}],
             "actionItems":[{"text":"t"}],
             "definitions":[{"term":"t","definition":"d"}],
             "examQuestions":[{"question":"q","answer":"a"}]}
            """.utf8)
        )
        XCTAssertEqual(note.inReadingOrder.count, 6)
        for section in note.inReadingOrder {
            XCTAssertTrue(SectionCatalogue.isKnown(section.key), section.key)
        }
    }

    /// The catalogue's heading for a typed section has to match the words the bespoke view draws,
    /// because `SectionCatalogue` now claims it does — a second renderer reads the heading from
    /// there. `examQuestions` is the one where the key and the wording differ on purpose.
    func testTypedSectionHeadingsMatchWhatTheScreenDraws() {
        XCTAssertEqual(SectionCatalogue.heading(for: "summary"), "Summary")
        XCTAssertEqual(SectionCatalogue.heading(for: "keyPoints"), "Key points")
        XCTAssertEqual(SectionCatalogue.heading(for: "outline"), "Outline")
        XCTAssertEqual(SectionCatalogue.heading(for: "actionItems"), "Action items")
        XCTAssertEqual(SectionCatalogue.heading(for: "definitions"), "Definitions")
        XCTAssertEqual(SectionCatalogue.heading(for: "examQuestions"), "Practice questions")
    }

    /// What the Mac's renderer is handed for a key this build has never heard of: a `.subject`
    /// case, carrying its records, under a **derived** heading.
    ///
    /// Spec test 9. `testAnUnknownSectionReadsLastRatherThanNotAtAll` above already pins the
    /// *order*; this pins the *shape and the words*, which is what the renderer switches on — a
    /// generic case and a heading, never a drop. `isKnown` is asked as well because a derived
    /// heading can legitimately equal a written one, so equality alone would not prove the
    /// fallback ran.
    ///
    /// There is no Mac-specific assertion to make about reading order (spec test 8):
    /// `NoteSections` is platform-neutral, so there is exactly one order and
    /// `testAMathsNotePutsItsQuestionsAfterTheMaterialTheyTest` is it. Writing a Mac copy would
    /// create a second expectation that could drift from the first.
    func testAnUnknownKeyReachesTheRendererAsASubjectSectionWithADerivedHeading() throws {
        let sections = try JSONDecoder().decode(NoteSections.self, from: Data("""
        {"practicalWriteUps":[{"apparatus":"Bunsen burner","method":"Heat gently"}]}
        """.utf8))

        guard case .subject(let section) = try XCTUnwrap(sections.inReadingOrder.first) else {
            return XCTFail("an unknown key must arrive as .subject, not be dropped")
        }
        XCTAssertEqual(section.key, "practicalWriteUps")
        XCTAssertEqual(section.items.count, 1)
        XCTAssertFalse(SectionCatalogue.isKnown("practicalWriteUps"))
        XCTAssertEqual(SectionCatalogue.heading(for: "practicalWriteUps"), "Practical write ups")
    }
}
