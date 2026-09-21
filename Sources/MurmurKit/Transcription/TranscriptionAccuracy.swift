import Foundation

/// Scores a transcript against a reference.
///
/// ### Why this exists
///
/// Before this there was **no baseline**. The recogniser was known to be bad at mathematics
/// because a human read a transcript and was annoyed by it, and every change after that — a second
/// engine, a different chunk length, a new prompt — would have been argued for on the strength of
/// reading a few lines and forming an impression. That is not a measurement, and an unmeasured
/// change cannot be shown to have helped.
///
/// ### Why word error rate is not enough on its own
///
/// WER treats every word as worth the same. In a ninety-minute trigonometry lecture, π might be
/// spoken forty times out of twelve thousand words: losing **every single one** of them costs
/// 0.3% WER. A change that took WER from 8% to 2% while still eating every π would look like a
/// triumph and would leave the notes exactly as useless as they were, because the notes are about
/// the mathematics and the mathematics is entirely in the rare words.
///
/// So the vocabulary score is not a refinement of the WER, it is the number that actually decides
/// whether this app works. The WER is here to catch the opposite failure — a change that rescues
/// π by wrecking the prose around it.
public enum TranscriptionAccuracy: Sendable {

    // MARK: - Word error rate

    /// The three ways a hypothesis can differ from a reference, counted.
    public struct ErrorRate: Equatable, Sendable {
        public let substitutions: Int
        public let deletions: Int
        public let insertions: Int
        /// Words in the reference. The denominator.
        public let referenceWords: Int

        public init(substitutions: Int, deletions: Int, insertions: Int, referenceWords: Int) {
            self.substitutions = substitutions
            self.deletions = deletions
            self.insertions = insertions
            self.referenceWords = referenceWords
        }

        public var errors: Int { substitutions + deletions + insertions }

        /// (S + D + I) / N, the standard definition.
        ///
        /// Note it is **not** capped at 1. A hypothesis longer than the reference can score above
        /// 100%, and that is the correct behaviour rather than a bug to clamp away: a recogniser
        /// that hallucinates three hundred words of nothing over a ten-word utterance is worse
        /// than one that returns silence, and a capped metric cannot say so.
        public var rate: Double {
            referenceWords > 0 ? Double(errors) / Double(referenceWords) : (errors > 0 ? 1 : 0)
        }

        public var percentage: Double { rate * 100 }

        public var summary: String {
            String(
                format: "WER %.1f%% (%d errors in %d words: %dS %dD %dI)",
                percentage, errors, referenceWords, substitutions, deletions, insertions
            )
        }
    }

    /// Levenshtein over words, with the three edit kinds counted separately.
    ///
    /// Separately rather than as one total because they mean different things about the engine:
    /// deletions are an engine that stopped listening, insertions are one that invented, and
    /// substitutions are one that misheard. Murmur's actual problem is entirely substitutions and
    /// deletions ("radian" → "radium" is a substitution; the π vanishing out of "five pi over
    /// three" is a deletion), and a single number could not have told us that.
    public static func wordErrorRate(reference: String, hypothesis: String) -> ErrorRate {
        let ref = words(reference)
        let hyp = words(hypothesis)

        guard !ref.isEmpty else {
            return ErrorRate(substitutions: 0, deletions: 0, insertions: hyp.count, referenceWords: 0)
        }
        // An empty hypothesis is every reference word deleted. Handled here and not by the table
        // below, which cannot cope with it: `for h in 1...hyp.count` is `1...0` when the engine
        // returned nothing, and a `ClosedRange` with its bounds that way round traps. Not a
        // hypothetical — a chunk the engine declines to guess at produces exactly this, and the
        // harness would have crashed on the first silent chunk of the first lecture it scored.
        guard !hyp.isEmpty else {
            return ErrorRate(substitutions: 0, deletions: ref.count, insertions: 0, referenceWords: ref.count)
        }

        // Full DP table carrying the three counts, not just the distance. Carrying them is what
        // lets the breakdown above be real rather than reconstructed by a second pass that could
        // disagree with the first about which path was taken.
        struct Cell { var s = 0; var d = 0; var i = 0; var total: Int { s + d + i } }

        var previous = (0...hyp.count).map { Cell(s: 0, d: 0, i: $0) }
        var current = previous

        for r in 1...ref.count {
            current[0] = Cell(s: 0, d: r, i: 0)
            for h in 1...hyp.count {
                if ref[r - 1] == hyp[h - 1] {
                    current[h] = previous[h - 1]
                    continue
                }
                var substitute = previous[h - 1]; substitute.s += 1
                var delete = previous[h]; delete.d += 1
                var insert = current[h - 1]; insert.i += 1

                // Ties broken substitution first, then deletion. Arbitrary but fixed, so the
                // breakdown is reproducible run to run; the total is identical either way.
                var best = substitute
                if delete.total < best.total { best = delete }
                if insert.total < best.total { best = insert }
                current[h] = best
            }
            swap(&previous, &current)
        }

        let result = previous[hyp.count]
        return ErrorRate(
            substitutions: result.s, deletions: result.d, insertions: result.i,
            referenceWords: ref.count
        )
    }

    // MARK: - The vocabulary that actually matters

    /// Spoken forms of the words a mathematics lecture lives or dies by.
    ///
    /// **Spoken forms, not symbols.** A transcript is words: the lecturer said "pi", not "π". The
    /// symbol appears later, in the notes, which is a different measurement on a different
    /// artefact. Putting "π" in this list would score every transcript at zero and measure
    /// nothing.
    ///
    /// Each entry carries the mis-hearings actually observed, so a report can say not just "π was
    /// lost" but "π was lost, and here is what it turned into" — which is the difference between
    /// knowing there is a problem and knowing what to do about it.
    public static let mathematicalVocabulary: [String] = [
        "pi", "radian", "radians", "theta", "cosine", "sine", "tangent",
        "cosecant", "secant", "cotangent", "arcsin", "arccos", "arctan",
        "lambda", "sigma", "delta", "alpha", "beta", "degrees", "inverse",
    ]

    /// How one term fared.
    public struct TermScore: Equatable, Sendable {
        public let term: String
        /// Times the reference says it.
        public let spoken: Int
        /// Times the hypothesis says it.
        public let heard: Int

        public init(term: String, spoken: Int, heard: Int) {
            self.term = term
            self.spoken = spoken
            self.heard = heard
        }

        /// Occurrences that survived. Capped at `spoken`, so an engine that emits "pi" nine times
        /// for three real ones cannot score above 100% — the extra six are errors, and they are
        /// already counted as insertions by the WER.
        public var recovered: Int { min(spoken, heard) }
        public var lost: Int { spoken - recovered }
        public var recall: Double { spoken > 0 ? Double(recovered) / Double(spoken) : 1 }
    }

    /// Per-term and overall recall of a named vocabulary.
    public struct VocabularyScore: Equatable, Sendable {
        public let terms: [TermScore]

        public init(terms: [TermScore]) { self.terms = terms }

        /// Only terms the reference actually contains. A lecture with no cosecant in it must not
        /// be scored on cosecant — averaging in a term that was never spoken would dilute every
        /// real result towards 100%.
        public var present: [TermScore] { terms.filter { $0.spoken > 0 } }

        public var spoken: Int { present.reduce(0) { $0 + $1.spoken } }
        public var recovered: Int { present.reduce(0) { $0 + $1.recovered } }
        public var lost: Int { spoken - recovered }

        public var recall: Double { spoken > 0 ? Double(recovered) / Double(spoken) : 1 }
        public var percentage: Double { recall * 100 }

        public var summary: String {
            guard spoken > 0 else { return "vocabulary: none of the listed terms were spoken" }
            let missing = present.filter { $0.lost > 0 }.map { "\($0.term) ×\($0.lost)" }
            let tail = missing.isEmpty ? "" : "; lost: \(missing.joined(separator: ", "))"
            return String(
                format: "vocabulary %.1f%% (%d of %d occurrences survived)%@",
                percentage, recovered, spoken, tail
            )
        }
    }

    /// Count how many occurrences of each term survived from reference to hypothesis.
    ///
    /// Occurrence counting rather than position-aligned matching, deliberately. The question this
    /// answers is "did the word survive at all", and a π that is present but attached to the wrong
    /// fraction is a far smaller problem than a π that is gone — the notes model can re-attach a
    /// symbol from context and cannot conjure one that was never transcribed. Position-aligned
    /// matching would score those two failures the same, and they are not the same.
    public static func vocabularyScore(
        terms: [String] = mathematicalVocabulary,
        reference: String,
        hypothesis: String
    ) -> VocabularyScore {
        let ref = words(reference)
        let hyp = words(hypothesis)

        return VocabularyScore(terms: terms.map { term in
            let key = normalise(term)
            return TermScore(
                term: term,
                spoken: ref.filter { $0 == key }.count,
                heard: hyp.filter { $0 == key }.count
            )
        })
    }

    // MARK: - Scoring a transcript that carries disagreement markers

    /// Pull the two readings out of a combined transcript.
    ///
    /// `⟦five over ∥ five pi over⟧ three` becomes ("five over three", "five pi over three"). Text
    /// outside any marker is common to both. Malformed input — an unmatched bracket, a marker with
    /// no separator — is passed through verbatim on both sides rather than throwing: this is a
    /// measurement tool, and a harness that refuses to score a damaged transcript cannot tell you
    /// how damaged it is.
    public static func readings(of combined: String) -> (primary: String, secondary: String) {
        var primary = ""
        var secondary = ""
        var index = combined.startIndex

        while index < combined.endIndex {
            guard let open = combined[index...].firstIndex(of: TranscriptMarker.open) else {
                primary += combined[index...]
                secondary += combined[index...]
                break
            }
            primary += combined[index..<open]
            secondary += combined[index..<open]

            let bodyStart = combined.index(after: open)
            guard let close = combined[bodyStart...].firstIndex(of: TranscriptMarker.close) else {
                // Unmatched opener: everything after it is one undifferentiated lump.
                primary += combined[open...]
                secondary += combined[open...]
                break
            }
            let body = combined[bodyStart..<close]
            if let separator = body.firstIndex(of: TranscriptMarker.separator) {
                primary += body[..<separator].trimmingCharacters(in: .whitespaces)
                secondary += body[body.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            } else {
                primary += body
                secondary += body
            }
            index = combined.index(after: close)
        }

        return (primary, secondary)
    }

    /// Everything the harness measured, in one value.
    public struct Report: Equatable, Sendable {
        public let errorRate: ErrorRate
        public let vocabulary: VocabularyScore

        public init(errorRate: ErrorRate, vocabulary: VocabularyScore) {
            self.errorRate = errorRate
            self.vocabulary = vocabulary
        }

        public var summary: String { "\(errorRate.summary) | \(vocabulary.summary)" }
    }

    public static func score(
        reference: String,
        hypothesis: String,
        vocabulary: [String] = mathematicalVocabulary
    ) -> Report {
        Report(
            errorRate: wordErrorRate(reference: reference, hypothesis: hypothesis),
            vocabulary: vocabularyScore(terms: vocabulary, reference: reference, hypothesis: hypothesis)
        )
    }

    /// Score a combined transcript on the assumption that every marker is resolved correctly.
    ///
    /// **This is an upper bound and must always be reported as one.** It says what the notes model
    /// could achieve if it never once picked the wrong reading, which it certainly will not. The
    /// number is still worth having, because it separates two questions that look the same from
    /// the outside: "is the right answer anywhere in the transcript" and "did the model find it".
    /// If the oracle score is bad, no prompt can rescue it — the information is not there, and the
    /// second engine is not earning its memory.
    ///
    /// Markers are resolved independently and greedily, one at a time, keeping whichever reading
    /// lowers the whole-transcript error. Greedy rather than exhaustive because 2ⁿ over a lecture's
    /// worth of markers is not a computation, and the markers are separated by agreed text, so a
    /// choice at one marker barely constrains the next.
    public static func oracleScore(
        reference: String,
        combined: String,
        vocabulary: [String] = mathematicalVocabulary
    ) -> Report {
        let markers = combined.filter { $0 == TranscriptMarker.open }.count
        guard markers > 0 else { return score(reference: reference, hypothesis: combined, vocabulary: vocabulary) }

        var resolved = combined
        for _ in 0..<markers {
            guard let open = resolved.firstIndex(of: TranscriptMarker.open),
                  let close = resolved[open...].firstIndex(of: TranscriptMarker.close)
            else { break }

            let bodyStart = resolved.index(after: open)
            let body = resolved[bodyStart..<close]
            let span = open...close

            let candidates: [String]
            if let separator = body.firstIndex(of: TranscriptMarker.separator) {
                candidates = [
                    String(body[..<separator]).trimmingCharacters(in: .whitespaces),
                    String(body[body.index(after: separator)...]).trimmingCharacters(in: .whitespaces),
                ]
            } else {
                candidates = [String(body)]
            }

            // Whole-transcript error for each choice, with every *later* marker left in place.
            // Leaving them in costs a little accuracy on the comparison — the markers' own
            // characters are tokens — but it costs it equally for both candidates, so the choice
            // between them is still made on the merits.
            let best = candidates.min { a, b in
                var withA = resolved; withA.replaceSubrange(span, with: a)
                var withB = resolved; withB.replaceSubrange(span, with: b)
                return wordErrorRate(reference: reference, hypothesis: withA).errors
                    < wordErrorRate(reference: reference, hypothesis: withB).errors
            }
            resolved.replaceSubrange(span, with: best ?? "")
        }

        return score(reference: reference, hypothesis: resolved, vocabulary: vocabulary)
    }

    // MARK: - Tokenising

    /// Split into comparable words.
    ///
    /// Case and punctuation are discarded, because no recogniser should be penalised for a comma
    /// and the reference transcripts are typed by a human who will not be consistent about them.
    /// Digits are kept as their own tokens, so "5" and "five" are — correctly — different words:
    /// they *are* different transcriptions, and a harness that normalised them together would hide
    /// half of what goes wrong with spoken numbers.
    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace })
            .map(normalise)
            .filter { !$0.isEmpty }
    }

    private static func normalise(_ piece: some StringProtocol) -> String {
        String(piece)
            .lowercased()
            .trimmingCharacters(in: .punctuationCharacters.union(.symbols))
    }
}
