import Foundation

/// The three characters that mark a place where two engines heard different words.
///
/// ### Why a marker at all, rather than picking a winner
///
/// Two recognisers can tell you *where* they differ. They cannot tell you *who is right* — with
/// two opinions and no third, every disagreement is a coin toss, which is exactly why ROVER-style
/// voting wants three systems or more. Murmur does have a third opinion, and it is a far better
/// one than another acoustic model would be: the notes model reads the whole lecture, so it knows
/// that a lesson which has just said "a full turn is 2π radians" is talking about angles, and that
/// "five over three" there is 5π/3. That context is unavailable to anything at this layer.
///
/// So this layer's job is to *preserve* the disagreement rather than resolve it, and hand it to
/// the one reader that can. Resolving here would throw away the evidence before it reached the
/// only thing equipped to use it.
///
/// ### Why these characters
///
/// Four requirements, and each one rules out the obvious alternatives.
///
/// 1. **A recogniser must not be able to produce them.** Parakeet and Whisper both decode from a
///    sub-word vocabulary trained on English text; what comes out is letters, digits, and the
///    handful of ASCII punctuation marks that occur in prose. Neither can emit U+27E6, U+2225 or
///    U+27E7 — not "is unlikely to", *cannot*, because the characters are not in either model's
///    output vocabulary. That is what makes a marker unforgeable from inside the audio, and it is
///    why ASCII was rejected: `[[a|b]]` is a sequence a transcript could contain by accident (a
///    lecturer reading out code, a recogniser mangling brackets), and then the notes model would
///    be parsing a marker that nobody wrote.
///
/// 2. **It must survive `fence()`.** The backend strips `<transcript>` and `</transcript>` from
///    transcript text, case-insensitively and tolerant of whitespace, to stop a speaker closing
///    the fence and making their words look authoritative. Nothing here contains `<` or `>`, so
///    the marker passes through untouched — and, just as importantly, cannot be used to *build* a
///    fence tag.
///
/// 3. **It must not be confusable with something a lecturer could say.** A person saying "open
///    double bracket" produces the words "open double bracket". They cannot produce the character.
///    The gap between what is spoken and what is written is the whole guarantee.
///
/// 4. **It must not read as an instruction.** `[NOTE: pick the better reading]` would be a
///    sentence inside untrusted input telling the model what to do, which is precisely the thing
///    `SYSTEM_PROMPT` spends four paragraphs forbidding. A bare symbolic bracket is data: it has
///    no verb, makes no claim, and asks for nothing. What it *means* is stated once, in the system
///    prompt, outside the fence, where Murmur's instructions are allowed to come from.
///
/// `∥` (U+2225, PARALLEL TO) and not `|`: the pipe is ASCII, so a recogniser could emit it, and it
/// would then split an alternation in the wrong place.
public enum TranscriptMarker: Sendable {

    /// U+27E6 MATHEMATICAL LEFT WHITE SQUARE BRACKET
    public static let open: Character = "\u{27E6}"
    /// U+2225 PARALLEL TO
    public static let separator: Character = "\u{2225}"
    /// U+27E7 MATHEMATICAL RIGHT WHITE SQUARE BRACKET
    public static let close: Character = "\u{27E7}"

    /// All three, for stripping. See `TranscriptCombiner.sanitise`.
    public static let all: Set<Character> = [open, separator, close]

    /// Wrap two readings of the same audio.
    ///
    /// Spaces around the separator are deliberate: without them `…three∥5π…` runs two words
    /// together for any reader, human or model, that is not specifically looking for the
    /// character.
    public static func alternation(_ a: String, _ b: String) -> String {
        "\(open)\(a) \(separator) \(b)\(close)"
    }
}

/// Merges two engines' readings of the same audio into one transcript that marks where they
/// disagreed.
///
/// ### The unit of disagreement is a word, not a chunk
///
/// The naive version compares the two strings and, if they differ at all, emits the whole 30-second
/// chunk twice inside one marker. That is correct and useless: a chunk is about eighty words, one
/// of them is the mis-heard π, and wrapping all eighty doubles the transcript's length while
/// telling the notes model nothing about *where* to look. Worse, it would fire on almost every
/// chunk — two engines essentially never punctuate a paragraph identically — so the markers would
/// carry no information at all.
///
/// So the two token streams are aligned by longest common subsequence and only the spans that
/// actually differ are marked. On a chunk where the engines agree except for one word, the output
/// is the chunk with one marker in it.
///
/// ### What counts as agreement
///
/// Case and edge punctuation are ignored when aligning: "Pi." and "pi" are the same word heard
/// twice, and marking that as a disagreement would bury the real ones under a hundred false
/// positives per lecture. Where the two agree, the *primary* engine's spelling is emitted,
/// punctuation and all — Parakeet punctuates and capitalises by itself, which is the property the
/// rest of Murmur's text handling is built on.
///
/// ### The stored transcript is still a faithful record
///
/// Nothing here rewrites a word. Every character that reaches the output came out of one engine or
/// the other; where they agreed there is one reading, where they did not there are both. That is a
/// *more* faithful record than either engine alone, not a less faithful one — it is the first time
/// the transcript has been able to say "this bit is uncertain" at all. The decision that the
/// transcript must not be silently corrected is untouched: interpretation still happens in the
/// notes, which can hedge, and not here, which cannot.
public enum TranscriptCombiner: Sendable {

    /// Above this many tokens on either side, the alignment degrades to one whole-block
    /// alternation instead of a word-level diff.
    ///
    /// The LCS table is O(n × m) cells. At the 30-second chunk this is designed for, both sides
    /// are around eighty tokens and the table is trivial. The cap exists because "call it with a
    /// whole 90-minute transcript" is a mistake someone will make eventually, and thirteen
    /// thousand tokens a side is a 169-million-cell allocation — an out-of-memory crash rather
    /// than a slow function. Degrading loudly beats dying: the caller still gets both readings,
    /// just without the alignment.
    static let maximumTokens = 4_000

    /// Combine a primary and a secondary reading of the same audio.
    ///
    /// Order matters only for which spelling wins where the two agree, and for the order the two
    /// readings appear in inside a marker. Neither is a claim that the primary is more likely to
    /// be right; the prompt is explicit that the two readings are not ranked.
    public static func combine(primary: String, secondary: String) -> String {
        let a = sanitise(primary)
        let b = sanitise(secondary)

        // One engine produced nothing — a failed chunk, or silence one of them declined to guess
        // at. There is no disagreement to mark, because there is only one reading. Marking it as
        // an alternation against an empty string would invent a dispute that did not happen, and
        // would hand the notes model a marker with nothing in one half of it.
        if a.isEmpty { return b }
        if b.isEmpty { return a }

        let left = tokenise(a)
        let right = tokenise(b)

        if left.count > maximumTokens || right.count > maximumTokens {
            return TranscriptMarker.alternation(a, b)
        }

        // Identical after normalisation: the overwhelmingly common case on ordinary prose, and
        // worth short-circuiting so the usual chunk costs a comparison rather than an LCS table.
        if left.map(\.key) == right.map(\.key) {
            return left.map(\.surface).joined(separator: " ")
        }

        return render(align(left, right))
    }

    // MARK: - Tokens

    struct Token: Equatable, Sendable {
        /// Exactly what the engine wrote, punctuation and capitals included.
        let surface: String
        /// What it is compared on: lowercased, with punctuation trimmed off both ends.
        let key: String
    }

    /// Split on whitespace and compute each token's comparison key.
    ///
    /// Punctuation is trimmed from the ends only, not the middle: "co-sign" and "cosign" are
    /// genuinely different readings of the same audio and must stay a disagreement, whereas
    /// "radian," and "radian" are the same word with a comma after it.
    static func tokenise(_ text: String) -> [Token] {
        text.split(whereSeparator: \.isWhitespace).map { piece in
            let surface = String(piece)
            let key = surface
                .trimmingCharacters(in: .punctuationCharacters.union(.symbols))
                .lowercased()
            // A token that is *entirely* punctuation trims to nothing. Keeping the surface as its
            // own key stops every such token matching every other one, which would align a stray
            // "—" in one reading against a stray "…" in the other and call it agreement.
            return Token(surface: surface, key: key.isEmpty ? surface.lowercased() : key)
        }
    }

    // MARK: - Alignment

    /// One stretch of the combined transcript.
    enum Span: Equatable, Sendable {
        /// Both engines heard these words. Surfaces are the primary's.
        case agreed([Token])
        /// They heard differently. Either side may be empty *before* `render` fixes that up.
        case diverged(primary: [Token], secondary: [Token])
    }

    /// Longest-common-subsequence alignment, collapsed into runs.
    static func align(_ left: [Token], _ right: [Token]) -> [Span] {
        let table = lcsTable(left.map(\.key), right.map(\.key))

        var spans: [Span] = []
        var agreedRun: [Token] = []
        var divergedLeft: [Token] = []
        var divergedRight: [Token] = []

        func flushDiverged() {
            guard !divergedLeft.isEmpty || !divergedRight.isEmpty else { return }
            spans.append(.diverged(primary: divergedLeft, secondary: divergedRight))
            divergedLeft = []
            divergedRight = []
        }

        func flushAgreed() {
            guard !agreedRun.isEmpty else { return }
            spans.append(.agreed(agreedRun))
            agreedRun = []
        }

        var i = 0
        var j = 0
        while i < left.count || j < right.count {
            if i < left.count, j < right.count, left[i].key == right[j].key {
                flushDiverged()
                agreedRun.append(left[i])
                i += 1
                j += 1
            } else {
                flushAgreed()
                // Walk whichever side the table says to drop. The comparison is `>=` on the
                // left branch so that a tie consumes the left token first, which keeps the
                // output stable rather than dependent on argument order.
                if j >= right.count || (i < left.count && table[i + 1][j] >= table[i][j + 1]) {
                    divergedLeft.append(left[i])
                    i += 1
                } else {
                    divergedRight.append(right[j])
                    j += 1
                }
            }
        }
        flushAgreed()
        flushDiverged()

        return spans
    }

    /// Classic LCS length table over the comparison keys.
    ///
    /// `table[i][j]` is the LCS length of `a[i...]` and `b[j...]` — indexed from the *end*, so the
    /// forward walk in `align` can read it directly without reversing anything.
    private static func lcsTable(_ a: [String], _ b: [String]) -> [[Int]] {
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        guard !a.isEmpty, !b.isEmpty else { return table }
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j]
                    ? table[i + 1][j + 1] + 1
                    : max(table[i + 1][j], table[i][j + 1])
            }
        }
        return table
    }

    // MARK: - Rendering

    /// Turn the aligned spans into text.
    ///
    /// ### The one-sided divergence, and why it is not left as it comes out of the alignment
    ///
    /// An insertion — one engine heard a word the other did not, which is exactly what happens
    /// when Parakeet drops the π out of "five pi over three" — produces a span with an empty side.
    /// Rendered literally that is `⟦ ∥ pi⟧`, and an alternation with nothing in one half is the
    /// one shape of marker that is genuinely ambiguous: is it "the word pi, or nothing", or is it
    /// a marker that got truncated? A reader cannot tell, and neither can a model.
    ///
    /// So a one-sided divergence borrows a neighbouring agreed word into *both* halves, which
    /// makes both sides real phrases: `⟦five over ∥ five pi over⟧ three`. The borrowed word is the
    /// one before it where there is one, because English is read left to right and the phrase
    /// reads better anchored at its start; the one after it otherwise.
    ///
    /// This costs a word of duplication at every insertion and buys a marker that is never empty
    /// on either side. The alternative considered and rejected was a sentinel character meaning
    /// "nothing here" — a fourth magic character to explain in the prompt, for a case this handles
    /// with words the lecturer actually said.
    static func render(_ spans: [Span]) -> String {
        anchored(spans).map { span in
            switch span {
            case .agreed(let tokens):
                return tokens.map(\.surface).joined(separator: " ")
            case .diverged(let primary, let secondary):
                let left = primary.map(\.surface).joined(separator: " ")
                let right = secondary.map(\.surface).joined(separator: " ")
                // Still one-sided after `anchored` did what it could, which means there was no
                // agreed word anywhere to borrow — one engine heard the entire chunk and the other
                // heard nothing. There is no disagreement to mark, so emit what was heard.
                if left.isEmpty { return right }
                if right.isEmpty { return left }
                return TranscriptMarker.alternation(left, right)
            }
        }
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    }

    /// Give every one-sided divergence a word on both sides, by **moving** a neighbouring agreed
    /// word into it.
    ///
    /// Moving, not copying, and that distinction is the bug this function was rewritten to fix.
    /// The first version copied the anchor into the marker and left it in the agreed run as well,
    /// so `"pi over two"` against `"over two"` came out as `⟦pi over ∥ over⟧ over two` — the
    /// anchor said twice, once inside the marker and once after it. A duplicated word in a
    /// transcript is worse than the empty half it was introduced to avoid: it is not obviously
    /// wrong, so nothing downstream would question it, and the notes would faithfully report a
    /// lecturer saying "over" twice.
    ///
    /// The word before is preferred to the word after, because English reads left to right and a
    /// phrase anchored at its start reads as a phrase. The word after is used when the divergence
    /// is at the very beginning, where there is nothing before it.
    static func anchored(_ spans: [Span]) -> [Span] {
        var result = spans

        for index in result.indices {
            guard case .diverged(let primary, let secondary) = result[index],
                  primary.isEmpty || secondary.isEmpty
            else { continue }

            if index > 0, case .agreed(var before) = result[index - 1], let anchor = before.popLast() {
                result[index - 1] = .agreed(before)
                result[index] = .diverged(primary: [anchor] + primary, secondary: [anchor] + secondary)
            } else if index + 1 < result.count,
                      case .agreed(var after) = result[index + 1], !after.isEmpty {
                let anchor = after.removeFirst()
                result[index + 1] = .agreed(after)
                result[index] = .diverged(primary: primary + [anchor], secondary: secondary + [anchor])
            }
        }

        // An agreed run whose only word was borrowed is now empty. Dropped here rather than left
        // for `render` to filter, so the spans a test looks at are the spans that get rendered.
        return result.filter {
            if case .agreed(let tokens) = $0 { return !tokens.isEmpty }
            return true
        }
    }

    // MARK: - Making the marker unforgeable

    /// Remove the three marker characters from engine output.
    ///
    /// Belt and braces over the argument on `TranscriptMarker` that neither model can emit them.
    /// The argument is about the models' output vocabularies, which is a fact about two third-party
    /// dependencies at their current versions — a fact this code does not control and cannot test.
    /// If it ever stops being true, the failure without this line is not a cosmetic one: a
    /// transcript could contain an unbalanced `⟧`, and the notes model would parse a marker that
    /// spans text nobody put in one.
    ///
    /// This is the one place text is altered, and it is deliberately not an exception to "the
    /// transcript is a faithful record": it removes characters that, by the argument above, no
    /// engine produced, so on every real transcript it is the identity function. The stripping is
    /// silent rather than logged because a log line per chunk for a condition that never fires is
    /// noise; if it ever does fire the missing character is invisible either way.
    static func sanitise(_ text: String) -> String {
        let cleaned = text.unicodeScalars.contains(where: { TranscriptMarker.all.contains(Character($0)) })
            ? String(text.filter { !TranscriptMarker.all.contains($0) })
            : text
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension Array {
    /// Bounds-checked subscript, so `render` can look at its neighbours without three guards per
    /// access. Deliberately private to this file — a general one invites the pattern everywhere.
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
