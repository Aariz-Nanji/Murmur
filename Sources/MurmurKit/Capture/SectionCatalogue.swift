/// What to call each note section, and what order to read it in.
///
/// **Pure data, and in MurmurKit deliberately.** MurmurKit may not import SwiftUI, so the view that
/// draws these lives in each app. This is the half both platforms can share: the Mac's own
/// renderer in Phase 2 reads the same headings and field order rather than inventing a second set.
///
/// **An unknown key is not an error.** The server's key list is closed, but the client should not
/// depend on being updated in step with it: a key it does not know must still reach the reader,
/// because dropping it would lose a lecture's content with nothing on screen saying so.
/// Everything here falls back rather than failing.
public enum SectionCatalogue {

    /// Written headings, field order, and the order sections are drawn in (the array's order).
    ///
    /// Keys and field names match the schemas in `backend/src/notes/prompts.ts` exactly;
    /// `SectionCatalogueTests` pins them against accidental edits here — it does not read
    /// `prompts.ts`, so a server-side rename is not caught by any test. `definitions` and `examQuestions` are typed on
    /// `NoteSections` and never swept, so their entries only fix where a renderer that wants to
    /// interleave them would put them.
    private static let known: [(key: String, heading: String, fields: [String])] = [
        ("results",         "Results",          ["name", "statement", "conditions"]),
        ("equations",       "Equations",        ["name", "equation", "symbols", "appliesWhen"]),
        ("definitions",     "Definitions",      ["term", "definition"]),
        ("workedExamples",  "Worked examples",  ["problem", "steps", "answer"]),
        ("algorithms",      "Algorithms",       ["name", "idea", "steps"]),
        ("codeSnippets",    "Code",             ["language", "code", "purpose"]),
        ("complexity",      "Complexity",       ["of", "time", "space", "why"]),
        ("tradeOffs",       "Trade-offs",       ["choice", "useWhen", "avoidWhen"]),
        ("chronology",      "Chronology",       ["date", "event"]),
        ("causeEffect",     "Cause and effect", ["cause", "consequence", "link"]),
        ("interpretations", "Interpretations",  ["question", "positions"]),
        ("figures",         "Figures",          ["name", "did"]),
        ("quotations",      "Quotations",       ["text", "source", "shows"]),
        ("themes",          "Themes",           []),
        ("techniques",      "Techniques",       ["device", "example", "effect"]),
        ("essayAngles",     "Essay angles",     ["argument", "evidence"]),
        ("diagrams",        "Diagrams",         ["title", "axes", "curves", "shift"]),
        ("reasoningChains", "Reasoning chains", ["premise", "steps", "conclusion"]),
        ("realExamples",    "Real examples",    ["example", "relevance"]),
        ("misconceptions",  "Misconceptions",   ["claim", "correction"]),
        ("watchOut",        "Watch out for",    []),
        ("examQuestions",   "Exam questions",   ["question", "answer"]),
    ]

    private static let index: [String: (heading: String, fields: [String], position: Int)] = {
        var map: [String: (heading: String, fields: [String], position: Int)] = [:]
        for (offset, entry) in known.enumerated() {
            map[entry.key] = (entry.heading, entry.fields, offset)
        }
        return map
    }()

    /// Whether someone has written words for this key, as opposed to it falling back to
    /// `derivedHeading`. Exposed so a test can tell the two apart — a derived heading can
    /// legitimately equal a written one ("results" → "Results").
    public static func isKnown(_ key: String) -> Bool { index[key] != nil }

    public static func heading(for key: String) -> String {
        index[key]?.heading ?? derivedHeading(for: key)
    }

    public static func fieldOrder(for key: String) -> [String] {
        index[key]?.fields ?? []
    }

    /// `workedExamples` → `Worked examples`. The fallback, and visible when the server knows
    /// something this build does not. A space goes only at a lower-to-upper boundary, so an
    /// acronym run such as `ODEs` stays together rather than splitting into single letters.
    public static func derivedHeading(for key: String) -> String {
        var words = ""
        var previous: Character?
        for character in key {
            if character.isUppercase, let previous, previous.isLowercase { words.append(" ") }
            words.append(character)
            previous = character
        }
        return words.prefix(1).uppercased() + words.dropFirst().lowercased()
    }

    /// Known sections in catalogue order, then anything unknown, alphabetically so the result is
    /// stable rather than dependent on dictionary iteration.
    public static func ordered(_ sections: [SubjectSection]) -> [SubjectSection] {
        sections.sorted { left, right in
            let l = index[left.key]?.position ?? Int.max
            let r = index[right.key]?.position ?? Int.max
            return l == r ? left.key < right.key : l < r
        }
    }
}
