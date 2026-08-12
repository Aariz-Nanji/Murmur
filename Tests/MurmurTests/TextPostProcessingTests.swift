import XCTest
@testable import MurmurCore

final class TextPostProcessingTests: XCTestCase {

    func testTrimsSurroundingWhitespace() {
        XCTAssertEqual(TextPostProcessor.process("   hello world  \n"), "hello world")
    }

    func testCollapsesRepeatedSpaces() {
        XCTAssertEqual(TextPostProcessor.process("hello     there  friend"), "hello there friend")
    }

    func testKeepsPunctuationAndCapitalisationFromTheEngine() {
        // Parakeet emits punctuation itself; we must not "helpfully" rewrite it.
        let input = "Let's ship it. Then we test, right?"
        XCTAssertEqual(TextPostProcessor.process(input), input)
    }

    func testRemovesSpaceBeforeTightPunctuation() {
        XCTAssertEqual(TextPostProcessor.process("hello , world ."), "hello, world.")
        XCTAssertEqual(TextPostProcessor.process("done ?"), "done?")
    }

    func testDoesNotTouchSpaceAfterPunctuation() {
        XCTAssertEqual(TextPostProcessor.process("one, two, three"), "one, two, three")
    }

    func testNormalisesNonBreakingSpacesAndTabs() {
        XCTAssertEqual(TextPostProcessor.process("hello\u{00A0}\u{00A0}world\tagain"), "hello world again")
    }

    func testStripsControlCharactersButKeepsNewlines() {
        XCTAssertEqual(TextPostProcessor.process("line one\nline\u{0007} two"), "line one\nline two")
    }

    func testCapsConsecutiveBlankLines() {
        XCTAssertEqual(TextPostProcessor.process("a\n\n\n\nb"), "a\n\nb")
    }

    // MARK: - Empty / filler handling (FR-3)

    func testEmptyInputReturnsNil() {
        XCTAssertNil(TextPostProcessor.process(""))
        XCTAssertNil(TextPostProcessor.process("    "))
        XCTAssertNil(TextPostProcessor.process("\n\n"))
    }

    func testWholeResultBeingFillerReturnsNil() {
        XCTAssertNil(TextPostProcessor.process("um"))
        XCTAssertNil(TextPostProcessor.process("Uh."))
        XCTAssertNil(TextPostProcessor.process("um, uh"))
        XCTAssertNil(TextPostProcessor.process("Hmm..."))
    }

    func testFillerInsideRealSpeechIsKept() {
        // Conservative on purpose — rewriting mid-sentence is the Phase 2 AI pass's job.
        XCTAssertEqual(TextPostProcessor.process("um, the point is this"), "um, the point is this")
        XCTAssertEqual(TextPostProcessor.process("I said uh hello"), "I said uh hello")
    }

    func testSingleRealWordSurvives() {
        XCTAssertEqual(TextPostProcessor.process("yes"), "yes")
        XCTAssertEqual(TextPostProcessor.process("Murmur."), "Murmur.")
    }

    func testPunctuationOnlyResultIsRejected() {
        XCTAssertNil(TextPostProcessor.process("..."))
        XCTAssertNil(TextPostProcessor.process("?"))
    }
}
