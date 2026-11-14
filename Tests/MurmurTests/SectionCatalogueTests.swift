import XCTest
@testable import MurmurKit

final class SectionCatalogueTests: XCTestCase {

    /// The keys the six subject templates emit in `backend/src/notes/prompts.ts`, minus the two
    /// already typed on `NoteSections`, copied here by hand. This pins the catalogue against
    /// accidental client edits; it does not read the server, so a server-side rename fails nothing.
    private static let serverKeys = [
        "algorithms", "causeEffect", "chronology", "codeSnippets", "complexity", "diagrams",
        "equations", "essayAngles", "figures", "interpretations", "misconceptions", "quotations",
        "realExamples", "reasoningChains", "results", "techniques", "themes", "tradeOffs",
        "watchOut", "workedExamples",
    ]

    func testEveryServerKeyHasAWrittenHeading() {
        for key in Self.serverKeys {
            let heading = SectionCatalogue.heading(for: key)
            XCTAssertFalse(heading.isEmpty, key)
            // `derivedHeading` is the fallback for keys nobody has written words for. Every key
            // the server actually emits should have better than that. Asking `isKnown` rather than
            // comparing strings: a derived heading can equal a written one ("results").
            XCTAssertTrue(SectionCatalogue.isKnown(key), key)
        }
    }

    func testHeadingsReadLikeWords() {
        XCTAssertEqual(SectionCatalogue.heading(for: "workedExamples"), "Worked examples")
        XCTAssertEqual(SectionCatalogue.heading(for: "tradeOffs"), "Trade-offs")
        XCTAssertEqual(SectionCatalogue.heading(for: "causeEffect"), "Cause and effect")
        XCTAssertEqual(SectionCatalogue.heading(for: "watchOut"), "Watch out for")
    }

    /// The property the whole design rests on: an unknown key degrades to a worse label, never to
    /// missing content.
    func testAnUnknownKeyGetsADerivedHeadingRatherThanNothing() {
        XCTAssertEqual(SectionCatalogue.heading(for: "sightReadingDrills"), "Sight reading drills")
        XCTAssertFalse(SectionCatalogue.heading(for: "zzz").isEmpty)
    }

    /// Records read in the order the lecture gave them: what it is called, then what it says.
    func testFieldOrderPutsTheNameFirst() {
        XCTAssertEqual(SectionCatalogue.fieldOrder(for: "equations").first, "name")
        XCTAssertEqual(SectionCatalogue.fieldOrder(for: "workedExamples").first, "problem")
    }

    func testOrderingIsStableAndPutsKnownSectionsFirst() {
        let sections = [
            SubjectSection(key: "zzzUnknown", items: [.record([SubjectField(label: "a", value: "b")])]),
            SubjectSection(key: "misconceptions", items: [.record([SubjectField(label: "a", value: "b")])]),
            SubjectSection(key: "equations", items: [.record([SubjectField(label: "a", value: "b")])]),
        ]
        XCTAssertEqual(
            SectionCatalogue.ordered(sections).map(\.key),
            ["equations", "misconceptions", "zzzUnknown"]
        )
    }

    /// Field names as `prompts.ts` spelled them when this was written, in reading order. Pins the
    /// catalogue against accidental client edits (a dropped name would silently sort to the back);
    /// like `serverKeys`, it cannot notice the server changing.
    func testFieldOrderMatchesTheCheckedInFieldNames() {
        let expected: [String: [String]] = [
            "codeSnippets": ["language", "code", "purpose"],
            "complexity": ["of", "time", "space", "why"],
            "tradeOffs": ["choice", "useWhen", "avoidWhen"],
            "causeEffect": ["cause", "consequence", "link"],
            "interpretations": ["question", "positions"],
            "figures": ["name", "did"],
            "quotations": ["text", "source", "shows"],
            "techniques": ["device", "example", "effect"],
            "essayAngles": ["argument", "evidence"],
            "diagrams": ["title", "axes", "curves", "shift"],
            "realExamples": ["example", "relevance"],
            "misconceptions": ["claim", "correction"],
            "chronology": ["date", "event"],
        ]
        for (key, fields) in expected {
            XCTAssertEqual(SectionCatalogue.fieldOrder(for: key), fields, key)
        }
    }

    func testAnAcronymInAKeyIsNotSplitIntoLetters() {
        XCTAssertEqual(SectionCatalogue.derivedHeading(for: "ODEs"), "Odes")
        XCTAssertEqual(SectionCatalogue.derivedHeading(for: "solvingODEs"), "Solving odes")
    }
}
