import XCTest
@testable import MurmurKit

/// The measurement harness, and the baseline it produces on a real lecture.
///
/// Before this suite there was no number at all for how bad Murmur's transcription is. The last
/// section of this file establishes one, from a real excerpt of a real trigonometry lecture, so
/// that every later change can be shown to have helped or not.
final class TranscriptionAccuracyTests: XCTestCase {

    // MARK: - Word error rate

    func testAPerfectTranscriptScoresZero() {
        let rate = TranscriptionAccuracy.wordErrorRate(
            reference: "a full turn is two pi radians",
            hypothesis: "a full turn is two pi radians"
        )
        XCTAssertEqual(rate.errors, 0)
        XCTAssertEqual(rate.rate, 0)
        XCTAssertEqual(rate.referenceWords, 7)
    }

    func testCaseAndPunctuationAreNotErrors() {
        let rate = TranscriptionAccuracy.wordErrorRate(
            reference: "A full turn is two pi radians.",
            hypothesis: "a full turn is two pi radians"
        )
        XCTAssertEqual(rate.errors, 0)
    }

    /// The three edit kinds are counted separately because they mean different things about the
    /// engine, and a single total could not tell them apart. Murmur's actual damage is
    /// substitutions and deletions; if a future change starts producing insertions, that is an
    /// engine that has begun inventing and it must be visible.
    func testTheThreeEditKindsAreCountedSeparately() {
        XCTAssertEqual(
            TranscriptionAccuracy.wordErrorRate(reference: "the radian", hypothesis: "the radium"),
            TranscriptionAccuracy.ErrorRate(substitutions: 1, deletions: 0, insertions: 0, referenceWords: 2)
        )
        XCTAssertEqual(
            TranscriptionAccuracy.wordErrorRate(reference: "five pi over three", hypothesis: "five over three"),
            TranscriptionAccuracy.ErrorRate(substitutions: 0, deletions: 1, insertions: 0, referenceWords: 4)
        )
        XCTAssertEqual(
            TranscriptionAccuracy.wordErrorRate(reference: "five over three", hypothesis: "five pi over three"),
            TranscriptionAccuracy.ErrorRate(substitutions: 0, deletions: 0, insertions: 1, referenceWords: 3)
        )
    }

    /// **Not capped at 100%, deliberately.** An engine that hallucinates three hundred words over
    /// a ten-word utterance is worse than one that returns silence, and a clamped metric cannot
    /// say so. This is the assertion that stops someone "tidying up" the definition.
    func testAHallucinatingEngineCanScoreAboveOneHundredPercent() {
        let rate = TranscriptionAccuracy.wordErrorRate(
            reference: "thank you",
            hypothesis: "thank you for watching please like and subscribe to the channel"
        )
        XCTAssertGreaterThan(rate.percentage, 100)
    }

    func testAnEmptyHypothesisLosesEveryWord() {
        let rate = TranscriptionAccuracy.wordErrorRate(reference: "one two three", hypothesis: "")
        XCTAssertEqual(rate.deletions, 3)
        XCTAssertEqual(rate.rate, 1)
    }

    /// Digits and their spelled-out forms are different words, on purpose. They *are* different
    /// transcriptions, and normalising them together would hide half of what goes wrong with
    /// spoken numbers — which in a mathematics lecture is most of what is said.
    func testDigitsAndWordsAreNotTheSameToken() {
        XCTAssertEqual(
            TranscriptionAccuracy.wordErrorRate(reference: "five", hypothesis: "5").errors, 1
        )
    }

    // MARK: - The vocabulary that actually matters

    /// **The failure the whole harness exists to catch, demonstrated.**
    ///
    /// A transcript that loses every single π while getting everything else right scores a WER
    /// that looks like a success. Reading the two numbers side by side is the point: the WER says
    /// "2%, excellent" and the vocabulary score says "every π is gone, this is useless".
    func testATinyWordErrorRateCanStillEatEveryPi() {
        let reference = String(repeating: "the angle is five pi over three and so on and on ", count: 10)
        let hypothesis = String(repeating: "the angle is five over three and so on and on ", count: 10)

        let report = TranscriptionAccuracy.score(reference: reference, hypothesis: hypothesis)

        XCTAssertLessThan(report.errorRate.percentage, 10, "WER should look harmless: \(report.errorRate.summary)")
        XCTAssertEqual(report.vocabulary.recall, 0, "every pi should be gone: \(report.vocabulary.summary)")
        XCTAssertEqual(report.vocabulary.lost, 10)
    }

    /// Terms the lecture never used must not be scored. Averaging in a cosecant nobody said would
    /// drag every real result towards 100% and make the number meaningless.
    func testTermsThatWereNeverSpokenAreNotScored() {
        let score = TranscriptionAccuracy.vocabularyScore(
            reference: "the radian is the unit",
            hypothesis: "the radium is the unit"
        )
        XCTAssertEqual(score.present.map(\.term), ["radian"])
        XCTAssertEqual(score.spoken, 1)
        XCTAssertEqual(score.recall, 0)
    }

    /// An engine that emitted "pi" nine times for three real ones must not score above 100%. The
    /// six extra are errors and the WER already counts them as insertions; letting them inflate
    /// recall would make spamming a term a winning strategy.
    func testExtraOccurrencesDoNotScoreAboveFullRecall() {
        let score = TranscriptionAccuracy.vocabularyScore(
            terms: ["pi"],
            reference: "pi pi pi",
            hypothesis: "pi pi pi pi pi pi pi pi pi"
        )
        XCTAssertEqual(score.recall, 1)
        XCTAssertEqual(score.recovered, 3)
    }

    func testTheSummaryNamesWhatWasLost() {
        let score = TranscriptionAccuracy.vocabularyScore(
            reference: "five pi over three in radians",
            hypothesis: "five over three in radium"
        )
        XCTAssertTrue(score.summary.contains("pi"), score.summary)
        XCTAssertTrue(score.summary.contains("radians"), score.summary)
    }

    // MARK: - Reading a transcript that carries markers

    func testTheTwoReadingsCanBeSeparatedAgain() {
        let combined = TranscriptCombiner.combine(
            primary: "five over three",
            secondary: "five pi over three"
        )
        let readings = TranscriptionAccuracy.readings(of: combined)
        XCTAssertEqual(readings.primary, "five over three")
        XCTAssertEqual(readings.secondary, "five pi over three")
    }

    func testTextOutsideAMarkerIsCommonToBothReadings() {
        let combined = TranscriptCombiner.combine(
            primary: "the angle is radium exactly",
            secondary: "the angle is radian exactly"
        )
        let readings = TranscriptionAccuracy.readings(of: combined)
        XCTAssertEqual(readings.primary, "the angle is radium exactly")
        XCTAssertEqual(readings.secondary, "the angle is radian exactly")
    }

    /// A measurement tool that refused to score a damaged transcript could not tell you how
    /// damaged it was. Malformed markers pass through rather than throwing.
    func testAMalformedMarkerIsNotAnError() {
        let broken = "some text \(TranscriptMarker.open)unterminated and then some more"
        let readings = TranscriptionAccuracy.readings(of: broken)
        XCTAssertTrue(readings.primary.contains("unterminated"))
        XCTAssertTrue(readings.secondary.contains("unterminated"))
    }

    /// The oracle is an **upper bound** and is labelled as one everywhere it is reported. It asks
    /// "is the right answer anywhere in the transcript", which is a different question from "did
    /// the notes model find it". If the oracle is bad, no prompt can rescue it.
    func testTheOracleResolvesEveryMarkerTheRightWay() {
        let combined = TranscriptCombiner.combine(
            primary: "five over three and the radium",
            secondary: "five pi over three and the radian"
        )
        let report = TranscriptionAccuracy.oracleScore(
            reference: "five pi over three and the radian",
            combined: combined
        )
        XCTAssertEqual(report.errorRate.errors, 0, report.errorRate.summary)
        XCTAssertEqual(report.vocabulary.recall, 1)
    }

    /// The discrimination for the oracle: it must be able to pick the *primary* reading too. An
    /// implementation that always took the second engine's text would pass the test above and be
    /// wrong in exactly half of all cases.
    func testTheOracleWillChooseTheFirstEngineWhenItIsRight() {
        let combined = TranscriptCombiner.combine(
            primary: "five pi over three",
            secondary: "five pie over three"
        )
        let report = TranscriptionAccuracy.oracleScore(
            reference: "five pi over three",
            combined: combined
        )
        XCTAssertEqual(report.errorRate.errors, 0, report.errorRate.summary)
    }

    // MARK: - The baseline, from a real lecture

    /// What the recogniser produced, and what was actually said.
    ///
    /// Six phrases from one trigonometry lecture, transcribed on the phone by Parakeet. This is
    /// not a constructed example: these are the strings that came out, and they are the reason the
    /// dual-engine pass exists.
    ///
    ///     heard                   said
    ///     "five over three"       5π/3
    ///     "Eleven high over six"  11π/6
    ///     "two by over three"     2π/3
    ///     "Three five over four"  3π/4
    ///     "the radium"            the radian
    ///     "walm up"               warm up
    ///
    /// The reference is the *spoken words*, not the symbols. The lecturer said "five pi over
    /// three"; π appears later, in the notes, which is a different artefact scored differently.
    /// Writing "π" here would score every transcript at zero and measure nothing.
    private static let saidAloud = """
        five pi over three eleven pi over six two pi over three three pi over four \
        the radian warm up
        """

    private static let parakeetHeard = """
        five over three Eleven high over six two by over three Three five over four \
        the radium walm up
        """

    /// **The baseline. There was no number here before.**
    ///
    /// Asserted as inequalities with a little headroom rather than as exact equalities, because
    /// the numbers are a property of this excerpt and the point is to pin the *shape* of the
    /// failure: a third of the words wrong, and — the number that matters — not one of the
    /// mathematical terms surviving.
    func testTheMeasuredBaselineOnRealRecogniserOutput() {
        let report = TranscriptionAccuracy.score(
            reference: Self.saidAloud,
            hypothesis: Self.parakeetHeard
        )

        // Measured: WER 30.0% (6 errors in 20 words: 5S 1D 0I)
        XCTAssertEqual(report.errorRate.referenceWords, 20)
        XCTAssertEqual(report.errorRate.errors, 6)
        XCTAssertEqual(report.errorRate.percentage, 30, accuracy: 0.05)
        // Substitutions and one deletion, no insertions: the engine is mishearing, not inventing.
        XCTAssertEqual(report.errorRate.insertions, 0)

        // Measured: vocabulary 0.0% (0 of 5 occurrences survived); lost: pi ×4, radian ×1.
        // Four π and one radian spoken; none transcribed. This is the failure, and a WER of 30%
        // understates it — the mathematics is *entirely* gone, not thirty percent gone.
        XCTAssertEqual(report.vocabulary.spoken, 5)
        XCTAssertEqual(report.vocabulary.recovered, 0)
        XCTAssertEqual(report.vocabulary.recall, 0)
    }

    /// What the combination logic does with a correct second reading.
    ///
    /// **This is a measurement of the combiner, not of WhisperKit.** The second reading below is
    /// supplied by this test, not produced by a model: there is no Neural Engine in a test runner
    /// and no device in this environment, so whether Whisper actually hears "radian" where
    /// Parakeet hears "radium" is not something this file can establish. What it *can* establish,
    /// and does, is that **if** the second engine gets these right then the terms reach the notes
    /// model — which is the entire mechanism the feature depends on. If this failed, no amount of
    /// engine quality would help.
    func testGivenACorrectSecondReadingEveryLostTermReachesTheNotes() {
        let combined = TranscriptCombiner.combine(
            primary: Self.parakeetHeard,
            secondary: Self.saidAloud
        )

        // Every term is now present in the stored transcript, inside a marker, for the notes model
        // to resolve from context. Measured: vocabulary 100.0% (5 of 5 occurrences survived).
        let literal = TranscriptionAccuracy.score(reference: Self.saidAloud, hypothesis: combined)
        XCTAssertEqual(literal.vocabulary.recall, 1, literal.vocabulary.summary)

        // Measured: WER 0.0% at the oracle — the upper bound, assuming the notes model never once
        // picks the wrong reading. It will sometimes; that is what the prompt's instruction to
        // hedge is for. The number's job is to show the information is *there*.
        let oracle = TranscriptionAccuracy.oracleScore(reference: Self.saidAloud, combined: combined)
        XCTAssertEqual(oracle.errorRate.errors, 0, oracle.errorRate.summary)

        // And the honest cost, measured rather than hand-waved: scoring the combined transcript
        // literally still shows 30% WER, all of it insertions — the second readings themselves.
        // A marked transcript is longer and noisier than a clean one; that is the price of not
        // guessing, and it is paid by the notes model rather than by the reader.
        XCTAssertEqual(literal.errorRate.insertions, 6)
        XCTAssertEqual(literal.errorRate.substitutions, 0)
        XCTAssertEqual(literal.errorRate.deletions, 0)
    }

    /// The discrimination for the pair above: a combiner that silently kept only the primary would
    /// leave the baseline exactly where it was. This is the assertion that would catch it.
    func testCombiningWithASecondReadingActuallyChangesTheScore() {
        let alone = TranscriptionAccuracy.score(
            reference: Self.saidAloud, hypothesis: Self.parakeetHeard
        )
        let combined = TranscriptCombiner.combine(
            primary: Self.parakeetHeard, secondary: Self.saidAloud
        )
        let together = TranscriptionAccuracy.score(reference: Self.saidAloud, hypothesis: combined)

        XCTAssertEqual(alone.vocabulary.recall, 0)
        XCTAssertGreaterThan(together.vocabulary.recall, alone.vocabulary.recall)
    }
}
