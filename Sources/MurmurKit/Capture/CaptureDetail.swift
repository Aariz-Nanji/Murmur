import Foundation

/// What the backend returns for each capture in a list.
///
/// Deliberately not the same type as `CapturePayload`. That one is what the phone *sends* —
/// it carries the full transcript and is built from a `RecordingSession`. This is what the
/// server *returns*, carrying a server-assigned `id` and derived fields like `hasNotes` that
/// the phone has no way to know. Collapsing the two would mean one type where half the fields
/// are meaningless in each direction.
public struct CaptureSummary: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let type: CaptureType
    public let title: String
    public let startedAt: Date
    public let durationSeconds: Int
    /// `transcribing | syncing | generating | ready | transcript_only | failed`. A plain string
    /// rather than an enum: the server owns this vocabulary, and an unrecognised value must not
    /// stop an old app from listing captures.
    public let status: String
    public let hasNotes: Bool
    /// Why the last attempt to generate notes gave up, in a sentence meant to be shown, or nil
    /// if it did not.
    ///
    /// Optional for two different reasons at once, and both matter. Most captures have no
    /// failure to report — and a server older than this field sends nothing, which must decode
    /// as "no failure known" rather than as an error.
    ///
    /// The server derives this from a closed set of sentences (`notes/failure.ts`); it is never
    /// `note_jobs.last_error`, which is operator-facing text assembled from provider SDK
    /// messages and has no business on a phone. Safe to render verbatim.
    public let noteFailure: String?

    /// Which folder the user filed this in, or nil for unfiled.
    ///
    /// Optional in both senses again: unfiled is the normal state, and a server older than folders
    /// sends nothing — which must read as "unfiled", not as a decode failure that empties the
    /// library. The synthesised `Decodable` gives that for free on an optional property; the
    /// behaviour is asserted rather than assumed, because it is the kind of thing a hand-written
    /// `init(from:)` added later would silently take away.
    public let folderId: String?

    public init(
        id: String, type: CaptureType, title: String, startedAt: Date,
        durationSeconds: Int, status: String, hasNotes: Bool, noteFailure: String? = nil,
        folderId: String? = nil
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.status = status
        self.hasNotes = hasNotes
        self.noteFailure = noteFailure
        self.folderId = folderId
    }
}

/// The generated note body. Every field is optional because which sections exist depends on the
/// capture type — a lecture gets study aids, a meeting gets action items (spec §5).
public struct NoteSections: Codable, Equatable, Sendable {
    public let summary: String?
    public let keyPoints: [String]?
    public let outline: [OutlineItem]?
    public let actionItems: [ActionItem]?
    public let definitions: [Definition]?
    public let examQuestions: [ExamQuestion]?

    public struct OutlineItem: Codable, Equatable, Sendable {
        public let heading: String
        public let points: [String]
        public let startMs: Int?
    }

    public struct ActionItem: Codable, Equatable, Sendable {
        public let text: String
        public let owner: String?
        public let dueDate: String?
    }

    public struct Definition: Codable, Equatable, Sendable {
        public let term: String
        public let definition: String
    }

    public struct ExamQuestion: Codable, Equatable, Sendable {
        public let question: String
        public let answer: String
    }

    /// True when there is nothing worth rendering, so the UI can show an empty state rather than
    /// a stack of empty headings.
    public var isEmpty: Bool {
        summary == nil && (keyPoints ?? []).isEmpty && (outline ?? []).isEmpty
            && (actionItems ?? []).isEmpty && (definitions ?? []).isEmpty
            && (examQuestions ?? []).isEmpty
    }
}

/// One generated version of the notes.
///
/// Notes are versioned rather than overwritten, so regenerating with a different model can be
/// compared against what came before instead of destroying it (spec §5).
public struct NoteVersion: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let sections: NoteSections
    public let model: String
    public let generatedAt: Date
}

/// A single capture with everything needed to render its detail screen.
public struct CaptureDetail: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let type: CaptureType
    public let title: String
    public let startedAt: Date
    public let durationSeconds: Int
    public let status: String
    public let hasNotes: Bool
    /// See `CaptureSummary.noteFailure`. Non-nil here is the *only* difference between the
    /// detail screen before a failed regeneration and after one — the capture's status, its
    /// notes and their timestamps are all exactly as they were.
    public let noteFailure: String?
    /// See `CaptureSummary.folderId`. Carried here as well so the detail screen can show which
    /// folder a recording is in without going back to the library's list to find out.
    public let folderId: String?

    /// Null while a capture is still syncing, and for a capture whose transcript never arrived.
    public let transcript: TranscriptBody?
    public let bookmarks: [CaptureBookmark]
    /// Newest first. Empty until note generation exists (sub-project 4), which is the normal
    /// state for every capture today — the UI must read that as "not yet", not as an error.
    public let notes: [NoteVersion]

    public struct TranscriptBody: Codable, Equatable, Sendable {
        public let fullText: String
        public let segments: [TranscriptSegment]
        public let engine: String
    }

    /// The most recent generated notes, if any.
    public var latestNotes: NoteVersion? { notes.first }
}
