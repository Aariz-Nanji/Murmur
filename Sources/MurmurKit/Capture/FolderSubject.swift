import Foundation

/// What is taught in a folder, which decides the shape of the notes written for lectures filed in
/// it — see `noteSchemaFor` in `backend/src/notes/prompts.ts`.
///
/// **A property of the folder, not the lecture.** A subject is a term's worth of lectures, and
/// asking per recording would be asking the same question every week for the same answer.
///
/// Null is a real answer and the one every folder gave before this shipped: no subject means the
/// general template, which is what the app has always rendered.
public enum FolderSubject: String, CaseIterable, Codable, Sendable, Hashable {
    case maths
    case science
    case history
    case english
    case economics

    /// The one case whose Swift spelling and wire spelling differ. This codebase uses camelCase
    /// for identifiers throughout, so `computerScience` is the stylistic choice here, with the
    /// raw value matched to the Postgres enum's `computer_science`.
    case computerScience = "computer_science"

    /// Drawn in the picker, so it is words rather than an identifier.
    public var displayName: String {
        switch self {
        case .maths: return "Maths"
        case .science: return "Science"
        case .history: return "History"
        case .english: return "English"
        case .economics: return "Economics"
        case .computerScience: return "Computer science"
        }
    }
}

/// The note sections a lecture gets, by its folder's subject: what the folder editor previews and
/// what the detail screen names while notes are being written.
///
/// Mirrors `noteSchemaFor` in `backend/src/notes/prompts.ts` for a lecture. Copied by hand, like
/// `SectionCatalogue`; `FolderSubjectTests` pins it, but nothing reads the server, so a change to
/// the templates there has to be made here too.
public enum LectureNoteShape {

    /// The sections every subject-shaped lecture keeps: what it was about, and how it went.
    public static let spineKeys = ["summary", "outline"]

    /// The sections that depend on the subject — the part of the note a subject changes.
    ///
    /// With no subject this is the general template's study aids. With one, the subject's own
    /// sections replace them (`keyPoints` included: a subject note has no generic bullet list).
    public static func subjectKeys(for subject: FolderSubject?) -> [String] {
        switch subject {
        case nil: return ["keyPoints", "definitions", "examQuestions"]
        case .maths: return ["results", "workedExamples", "watchOut", "examQuestions"]
        case .science: return ["equations", "definitions", "workedExamples", "misconceptions"]
        case .history: return ["chronology", "causeEffect", "interpretations", "figures"]
        case .english: return ["quotations", "themes", "techniques", "essayAngles"]
        case .economics: return ["diagrams", "definitions", "reasoningChains", "realExamples"]
        case .computerScience: return ["algorithms", "codeSnippets", "complexity", "tradeOffs"]
        }
    }

    /// What the speaker set: readings, homework and deadlines. Every lecture has it.
    public static let setWorkKey = "actionItems"

    /// Every section a lecture under this subject can get, in `SectionCatalogue` reading order.
    public static func sectionKeys(for subject: FolderSubject?) -> [String] {
        SectionCatalogue.ordered(spineKeys + subjectKeys(for: subject) + [setWorkKey], by: { $0 })
    }

    /// "Equations, definitions, worked examples and misconceptions": the subject's sections as one
    /// phrase, in sentence case.
    public static func subjectPhrase(for subject: FolderSubject?) -> String {
        let words = subjectKeys(for: subject).enumerated().map { offset, key in
            let heading = SectionCatalogue.heading(for: key)
            return offset == 0 ? heading : heading.lowercased()
        }
        guard let last = words.last else { return "" }
        guard words.count > 1 else { return last }
        return words.dropLast().joined(separator: ", ") + " and " + last
    }
}
