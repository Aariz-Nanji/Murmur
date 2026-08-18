import Foundation

/// Deterministic clean-up applied between the ASR engine and the text injector (FR-3).
///
/// No LLM in the MVP: everything here is pure string work so it costs ~0 ms of the latency
/// budget and behaves identically every time. The optional AI cleanup pass is Phase 2 (§8, P2-1).
public enum TextPostProcessor {

    /// Tokens that carry no meaning on their own. A result consisting *only* of these is
    /// treated as "didn't catch that" rather than inserting "um" into the user's document.
    private static let fillerTokens: Set<String> = [
        "um", "uh", "umm", "uhh", "hmm", "hm", "mm", "mhm", "erm", "er", "ah", "eh", "huh",
    ]

    /// Characters that should never be preceded by a space.
    private static let tightPunctuation: Set<Character> = [",", ".", "!", "?", ";", ":", "%", ")", "]", "}"]

    /// Clean a raw transcript. Returns `nil` when there is nothing worth inserting, which the
    /// engine surfaces as the HUD's "didn't catch that" state.
    public static func process(_ raw: String) -> String? {
        var text = raw

        // ASR engines occasionally emit control characters and non-breaking spaces; normalise
        // everything to plain spaces first so the collapsing step below sees one kind of gap.
        text = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        text = text.replacingOccurrences(of: "\t", with: " ")
        text = String(text.unicodeScalars.filter { scalar in
            scalar == "\n" || !CharacterSet.controlCharacters.contains(scalar)
        })

        text = collapseWhitespace(in: text)
        text = removeSpaceBeforePunctuation(in: text)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else { return nil }
        guard !isEntirelyFiller(text) else { return nil }

        return text
    }

    /// True when every word in the string is a filler token (with punctuation ignored).
    /// Deliberately conservative: "um, the point is" keeps its "um" — stripping mid-sentence
    /// fillers is a judgement call and belongs to the Phase 2 AI pass, not here.
    static func isEntirelyFiller(_ text: String) -> Bool {
        let words = text
            .lowercased()
            .split(whereSeparator: { !$0.isLetter })
            .map(String.init)
        guard !words.isEmpty else { return true }
        return words.allSatisfy { fillerTokens.contains($0) }
    }

    /// Collapse runs of spaces, but preserve intentional paragraph breaks.
    static func collapseWhitespace(in text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var lastWasSpace = false
        for character in text {
            if character == " " {
                if !lastWasSpace { result.append(character) }
                lastWasSpace = true
            } else {
                result.append(character)
                lastWasSpace = false
            }
        }
        // Trim spaces that now sit against a newline, and cap consecutive newlines at two.
        let lines = result.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var collapsed: [String] = []
        var blankRun = 0
        for line in lines {
            if line.isEmpty {
                blankRun += 1
                if blankRun > 1 { continue }
            } else {
                blankRun = 0
            }
            collapsed.append(line)
        }
        return collapsed.joined(separator: "\n")
    }

    static func removeSpaceBeforePunctuation(in text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            if tightPunctuation.contains(character), result.last == " " {
                result.removeLast()
            }
            result.append(character)
        }
        return result
    }
}
