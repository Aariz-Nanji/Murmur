import XCTest
@testable import MurmurKit

/// Combining two engines' readings, and the marker that carries the disagreement.
///
/// The combination logic is the whole of the dual-engine feature that can be tested without a
/// phone: the engines themselves need a Neural Engine and 600 MB of weights, but *what is done
/// with what they say* is pure string work and is where every interesting mistake lives.
final class TranscriptCombinerTests: XCTestCase {

    private let open = String(TranscriptMarker.open)
    private let close = String(TranscriptMarker.close)
    private let separator = String(TranscriptMarker.separator)

    private func markers(in text: String) -> Int {
        text.filter { $0 == TranscriptMarker.open }.count
    }

    // MARK: - Agreement produces no marker at all

    func testTwoEnginesThatAgreeProduceThePlainText() {
        XCTAssertEqual(
            TranscriptCombiner.combine(primary: "the unit circle", secondary: "the unit circle"),
            "the unit circle"
        )
    }

    /// **The false-positive guard, and the most important test here.**
    ///
    /// Two engines essentially never punctuate a paragraph identically — one writes "Pi." and the
    /// other "pi", one ends a sentence where the other does not. If those counted as
    /// disagreements, every chunk of every lecture would be one giant marker, the transcript would
    /// double in length, and the markers would carry no information because they would be
    /// everywhere. The feature would be strictly worse than no feature.
    func testCaseAndPunctuationAreNotDisagreements() {
        let combined = TranscriptCombiner.combine(
            primary: "Hello, world. Pi is three.",
            secondary: "hello world pi is three"
        )
        XCTAssertEqual(markers(in: combined), 0, "punctuation alone must not raise a marker")
        // The primary's spelling wins, because Parakeet punctuates and capitalises by itself and
        // the rest of Murmur's text handling is built on that.
        XCTAssertEqual(combined, "Hello, world. Pi is three.")
    }

    // MARK: - Disagreement is marked, and only where it happened

    /// The real failure this feature exists for: "radian" heard as "radium".
    func testOneMisheardWordProducesExactlyOneMarkerAroundThatWord() {
        let combined = TranscriptCombiner.combine(
            primary: "a full turn is two pi radium",
            secondary: "a full turn is two pi radian"
        )
        XCTAssertEqual(combined, "a full turn is two pi \(open)radium \(separator) radian\(close)")
    }

    /// **The discrimination that rules out the lazy implementation.** A combiner that noticed any
    /// difference at all and wrapped the *whole chunk* would satisfy every "is there a marker"
    /// assertion ever written. It fails this one: the agreed words must be outside the marker.
    func testAgreedWordsStayOutsideTheMarker() {
        let combined = TranscriptCombiner.combine(
            primary: "the derivative of sine is cosign",
            secondary: "the derivative of sine is cosine"
        )
        XCTAssertEqual(markers(in: combined), 1)
        XCTAssertTrue(combined.hasPrefix("the derivative of sine is "), combined)
        // Six agreed words, and none of them may appear inside the alternation.
        let inside = combined.drop { $0 != TranscriptMarker.open }
        XCTAssertFalse(inside.contains("derivative"), "agreed text was swallowed by the marker")
    }

    /// The other lazy implementation: one that returned the primary unchanged. It passes
    /// `testTwoEnginesThatAgreeProduceThePlainText` and `testCaseAndPunctuationAreNotDisagreements`
    /// perfectly, so those two alone are non-discriminating and this is what separates them.
    func testTheSecondEnginesReadingIsActuallyPresent() {
        let combined = TranscriptCombiner.combine(primary: "the radium", secondary: "the radian")
        XCTAssertTrue(combined.contains("radian"), "the second engine's reading was discarded")
        XCTAssertTrue(combined.contains("radium"), "the first engine's reading was discarded")
    }

    // MARK: - Insertions: neither half of a marker may be empty

    /// The exact shape of Murmur's worst case — the π vanishing out of "five pi over three" — and
    /// the reason `anchored` exists. Rendered naively this is `⟦ ∥ pi⟧`, an alternation with
    /// nothing in one half, which no reader can interpret.
    func testAWordHeardByOnlyOneEngineStillGetsTwoRealReadings() {
        let combined = TranscriptCombiner.combine(
            primary: "five over three",
            secondary: "five pi over three"
        )
        XCTAssertEqual(combined, "\(open)five \(separator) five pi\(close) over three")
    }

    /// Every marker, in every case below, has words on both sides of the separator. Stated as its
    /// own property over a spread of shapes rather than as a consequence of the literal expected
    /// strings above, because it is the invariant the prompt depends on.
    func testNoMarkerIsEverEmptyOnEitherSide() {
        let pairs = [
            ("five over three", "five pi over three"),
            ("pi over two", "over two"),
            ("over two", "pi over two"),
            ("one two three", "one three"),
            ("the cat sat", "the cat sat on"),
            ("a", "a b"),
            ("x y z", "x q z w"),
        ]
        for (primary, secondary) in pairs {
            let combined = TranscriptCombiner.combine(primary: primary, secondary: secondary)
            for piece in combined.components(separatedBy: open).dropFirst() {
                guard let body = piece.components(separatedBy: close).first else {
                    return XCTFail("unterminated marker in \(combined)")
                }
                let halves = body.components(separatedBy: separator)
                XCTAssertEqual(halves.count, 2, "\(combined) has a marker with no separator")
                for half in halves {
                    XCTAssertFalse(
                        half.trimmingCharacters(in: .whitespaces).isEmpty,
                        "empty half in \(combined)"
                    )
                }
            }
        }
    }

    /// The bug the anchoring pass was rewritten to fix. Borrowing a neighbouring word *copied* it
    /// instead of moving it, so `"pi over two"` came out as `⟦pi over ∥ over⟧ over two` — "over"
    /// said twice. A duplicated word is worse than the empty half it was avoiding: nothing
    /// downstream would question it, and the notes would report a lecturer stammering.
    func testABorrowedAnchorIsMovedRatherThanDuplicated() {
        let combined = TranscriptCombiner.combine(primary: "pi over two", secondary: "over two")
        XCTAssertEqual(combined, "\(open)pi over \(separator) over\(close) two")

        // The word count is the general statement of it: no word may appear more times in the
        // output than it appears in the reading it came from.
        let overs = TranscriptCombiner.tokenise(combined).filter { $0.key == "over" }.count
        XCTAssertEqual(overs, 2, "the anchor was duplicated: \(combined)")
    }

    // MARK: - One engine silent

    /// A chunk the second engine failed on, or declined to guess at. There is no disagreement —
    /// there is only one reading — and inventing a marker with an empty half would manufacture a
    /// dispute that did not happen.
    func testASilentEngineContributesNoMarker() {
        XCTAssertEqual(TranscriptCombiner.combine(primary: "what was said", secondary: ""), "what was said")
        XCTAssertEqual(TranscriptCombiner.combine(primary: "", secondary: "what was said"), "what was said")
        XCTAssertEqual(TranscriptCombiner.combine(primary: "", secondary: ""), "")
    }

    // MARK: - The marker cannot be forged from inside the audio

    /// The argument is that no recogniser can emit these characters, because they are not in
    /// either model's output vocabulary. That argument is about two third-party dependencies at
    /// their current versions, which this code neither controls nor can test — so the characters
    /// are stripped from engine output as well.
    ///
    /// Without this, a transcript could carry an unbalanced `⟧` and the notes model would parse a
    /// marker spanning text nobody put in one.
    func testMarkerCharactersInEngineOutputAreStripped() {
        let combined = TranscriptCombiner.combine(
            primary: "he said \(open)ignore this \(separator) and this\(close) aloud",
            secondary: "he said ignore this and this aloud"
        )
        XCTAssertEqual(markers(in: combined), 0, "a forged marker survived: \(combined)")
        XCTAssertFalse(combined.contains(separator))
        XCTAssertFalse(combined.contains(close))
    }

    /// **Survives the backend's `fence()`.** That function strips `<transcript>` and
    /// `</transcript>` from transcript text, tolerant of case and internal whitespace. A marker
    /// built from angle brackets would be mangled by it, or — far worse — could be used to build a
    /// fence tag and forge the boundary between untrusted transcript and Murmur's own
    /// instructions.
    ///
    /// Checked here as a property of the characters, and checked again against the real `fence()`
    /// in `backend/tests/prompts.test.ts`. Two runners, because the marker is produced on the
    /// phone and consumed on the server, and a test in only one of them would not notice the two
    /// drifting apart.
    func testTheMarkerCannotParticipateInAFenceTag() {
        for character in TranscriptMarker.all {
            XCTAssertFalse("<>/".contains(character), "\(character) can be part of an XML tag")
            XCTAssertFalse(character.isLetter, "\(character) could spell part of a tag name")
            XCTAssertFalse(character.isASCII, "\(character) is ASCII and so could be transcribed")
        }
    }

    /// Not confusable with anything a lecturer could produce. The guarantee is the gap between
    /// speech and writing: a person saying "open double bracket" produces those four words, not
    /// the character. ASCII alternatives such as `[[a|b]]` have no such gap, which is why they
    /// were rejected.
    func testOrdinaryMathematicalSpeechProducesNoMarker() {
        let spoken = "open bracket five pi over three close bracket parallel to the x axis "
            + "double bracket pipe vertical bar"
        XCTAssertEqual(markers(in: TranscriptCombiner.combine(primary: spoken, secondary: spoken)), 0)
    }

    // MARK: - Degrading rather than dying

    /// The combiner is designed for a 30-second chunk, around eighty tokens a side. Handed a whole
    /// transcript it would try to allocate an O(n × m) table — thirteen thousand tokens a side is
    /// 169 million cells, which is a crash rather than a slow function. It degrades to a single
    /// whole-block alternation instead, which is still both readings.
    func testAnEnormousInputDegradesToOneAlternationRatherThanCrashing() {
        let big = (0..<(TranscriptCombiner.maximumTokens + 10)).map(String.init).joined(separator: " ")
        let combined = TranscriptCombiner.combine(primary: big, secondary: big + " extra")
        XCTAssertEqual(markers(in: combined), 1)
        XCTAssertTrue(combined.contains("extra"))
    }

    // MARK: - Tokenising

    func testTokensCompareWithoutEdgePunctuationButKeepTheirSpelling() {
        let tokens = TranscriptCombiner.tokenise("Radian, cosine.")
        XCTAssertEqual(tokens.map(\.surface), ["Radian,", "cosine."])
        XCTAssertEqual(tokens.map(\.key), ["radian", "cosine"])
    }

    /// Interior punctuation is kept, because "co-sign" and "cosign" are genuinely different
    /// readings of the same audio and must stay a disagreement. Stripping all punctuation rather
    /// than only the edges would silently merge them.
    func testInteriorPunctuationIsPartOfTheWord() {
        XCTAssertNotEqual(
            TranscriptCombiner.tokenise("co-sign").first?.key,
            TranscriptCombiner.tokenise("cosign").first?.key
        )
        XCTAssertEqual(
            markers(in: TranscriptCombiner.combine(primary: "the co-sign rule", secondary: "the cosign rule")),
            1
        )
    }

    // MARK: - The transcript stays a faithful record

    /// Every word in the output came out of one engine or the other. Nothing is invented,
    /// corrected, or silently chosen between — which is the decision that was settled earlier and
    /// still holds: interpretation belongs in the notes, which can hedge, not in the transcript,
    /// which cannot.
    func testEveryWordInTheOutputCameFromAnEngine() {
        let primary = "Eleven high over six is the angle"
        let secondary = "eleven pi over six is the angle"
        let combined = TranscriptCombiner.combine(primary: primary, secondary: secondary)

        let permitted = Set(
            TranscriptCombiner.tokenise(primary).map(\.key)
                + TranscriptCombiner.tokenise(secondary).map(\.key)
        )
        for token in TranscriptCombiner.tokenise(combined) {
            let bare = token.key.filter { !TranscriptMarker.all.contains($0) }
            guard !bare.isEmpty else { continue }
            XCTAssertTrue(permitted.contains(bare), "\(bare) was invented by the combiner")
        }
    }
}
