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
