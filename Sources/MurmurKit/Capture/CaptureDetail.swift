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

    /// The opening of the note's summary, or nil when there is no note to summarise.
    ///
    /// What a library row says under the title. It comes down with the *list*, which is the whole
    /// point: the summary also lives on `NoteSections.summary`, but reaching it there costs one
    /// `fetchCapture(id:)` per row — nine round trips and nine transcripts to draw nine lines.
    ///
    /// Clipped by the server to a few hundred characters. That clip is a bound on the response
    /// rather than a line length, and it sits well above what one line shows, so a row's own
    /// truncation is what a reader sees. Not a substitute for the note: a screen that wants the
    /// summary in full has the detail, where it arrives whole.
    ///
    /// Nil covers every "nothing to say" case the server has — no note yet, a note whose template
    /// wrote no summary, a generation that failed — and it is nil and never `""`. A row drawing an
    /// empty string would leave a blank line where it had promised a sentence.
    public let noteSummary: String?

    /// Which folder the user filed this in, or nil for unfiled.
    ///
    /// Optional in both senses again: unfiled is the normal state, and a server older than folders
    /// sends nothing — which must read as "unfiled", not as a decode failure that empties the
    /// library. See `init(from:)`, which is where that tolerance now lives, and the tests that
    /// pin it on raw bytes.
    public let folderId: String?

    public init(
        id: String, type: CaptureType, title: String, startedAt: Date,
        durationSeconds: Int, status: String, hasNotes: Bool, noteFailure: String? = nil,
        noteSummary: String? = nil, folderId: String? = nil
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.status = status
        self.hasNotes = hasNotes
        self.noteFailure = noteFailure
        self.noteSummary = noteSummary
        self.folderId = folderId
    }

    // MARK: - Coding

    private enum CodingKeys: String, CodingKey {
        case id, type, title, startedAt, durationSeconds, status, hasNotes
        case noteFailure, noteSummary, folderId
    }

    /// Hand-written so that **no optional field can cost the user the lecture list**.
    ///
    /// The six fields a row cannot be drawn without are decoded strictly: without an id or a
    /// title there is nothing to put on screen, and a response missing them is a broken response,
    /// not an old one. Every optional below is decoded with `decodeIfPresent` *and* `try?`, which
    /// answers nil for three different wire shapes that all mean the same thing to a row — the
    /// key absent, as a server older than the field sends it; an explicit `null`, as today's
    /// server sends it; and a value of a shape this build did not expect.
    ///
    /// That third case is the one worth hand-writing for, because this project has already
    /// shipped it: a `subject` value the app had never heard of threw from `Folder`'s synthesised
    /// decoder and would have emptied the folder list, the chip row and the move sheet together —
    /// see `Folder.init(from:)`, which this mirrors. The arithmetic is the same here and the blast
    /// radius is larger: `listCaptures` decodes `[CaptureSummary]`, so one malformed field on one
    /// capture throws the *array*, and the library goes blank for a summary line.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        // Tolerant, although it is not optional — which is exactly why it needs saying. `type`
        // mirrors the backend's closed `capture_type` enum, and a value added there after this
        // build shipped throws out of the synthesised `RawRepresentable` decode. `listCaptures`
        // decodes `[CaptureSummary]`, so that throw costs the **array**: one unknown word empties
        // the lecture list, which is `Folder.init(from:)`'s `subject` bug with a larger blast
        // radius and the library on the line.
        //
        // Degrades to `.lecture` rather than to a new `.unknown` case. `CaptureType` is also what
        // `CapturePayload` *sends*, so an `.unknown` case would be a value a client could upload
        // into an enum the database refuses — a decode fix that creates a write bug. Nothing in
        // either app renders `type`, so being wrong about it costs nothing on screen, and a
        // library for reading lectures listing an unfamiliar capture as a lecture loses no content.
        //
        // The *key* is still required. `try container.decode(String.self, ...)` and not
        // `decodeIfPresent`: a response with no type is a broken response rather than an old one,
        // which is the same line this initialiser already draws between its strict fields and its
        // three tolerant optionals.
        let rawType = try container.decode(String.self, forKey: .type)
        type = CaptureType(rawValue: rawType) ?? .lecture
        title = try container.decode(String.self, forKey: .title)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        durationSeconds = try container.decode(Int.self, forKey: .durationSeconds)
        status = try container.decode(String.self, forKey: .status)
        hasNotes = try container.decode(Bool.self, forKey: .hasNotes)

        noteFailure = (try? container.decodeIfPresent(String.self, forKey: .noteFailure)) ?? nil
        noteSummary = (try? container.decodeIfPresent(String.self, forKey: .noteSummary)) ?? nil
        folderId = (try? container.decodeIfPresent(String.self, forKey: .folderId)) ?? nil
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

    /// Sections with no typed shape here, in the order `SectionCatalogue` says to draw them.
    public let subjectSections: [SubjectSection]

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
    ///
    /// Asks `inReadingOrder` rather than repeating its conditions: a seventh typed section would
    /// otherwise have to be remembered in two places, and the half that was forgotten would be
    /// the one that decides whether the reader sees the note at all.
    public var isEmpty: Bool { inReadingOrder.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case summary, keyPoints, outline, actionItems, definitions, examQuestions
    }

    /// The keys decoded above. Anything else is swept into `subjectSections`, so these must never
    /// appear in both — a science note would otherwise draw its definitions twice.
    private static let typedKeys: Set<String> = [
        "summary", "keyPoints", "outline", "actionItems", "definitions", "examQuestions",
    ]

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        keyPoints = try container.decodeIfPresent([String].self, forKey: .keyPoints)
        outline = try container.decodeIfPresent([OutlineItem].self, forKey: .outline)
        actionItems = try container.decodeIfPresent([ActionItem].self, forKey: .actionItems)
        definitions = try container.decodeIfPresent([Definition].self, forKey: .definitions)
        examQuestions = try container.decodeIfPresent([ExamQuestion].self, forKey: .examQuestions)

        // The same object read again as plain JSON, so keys this build has never heard of
        // survive. `CodingKeys` can only name keys known at compile time, which is exactly what
        // these are not. `try?` is a backstop rather than a live path: the typed pass above has already
        // proved the value is a keyed container and `AnyJSON` never throws, so this cannot fail
        // today — but if it ever did, it should cost the extra sections, not the note.
        let raw = (try? [String: AnyJSON](from: decoder)) ?? [:]
        subjectSections = SectionCatalogue.ordered(Self.sweep(raw, skipping: Self.typedKeys))
    }

    /// Written out by hand because the synthesised version, given the explicit `CodingKeys` above,
    /// would emit only the six typed keys and silently drop `subjectSections` — an encode followed
    /// by a decode would lose every subject section with nothing saying so. Each section is
    /// written under its own key, as the server wrote it.
    /// Lossy in one respect: a field that was an array of lines comes back as one string with
    /// newlines, which is what the client holds it as anyway.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(summary, forKey: .summary)
        try container.encodeIfPresent(keyPoints, forKey: .keyPoints)
        try container.encodeIfPresent(outline, forKey: .outline)
        try container.encodeIfPresent(actionItems, forKey: .actionItems)
        try container.encodeIfPresent(definitions, forKey: .definitions)
        try container.encodeIfPresent(examQuestions, forKey: .examQuestions)

        var dynamic = encoder.container(keyedBy: SectionKey.self)
        for section in subjectSections {
            try dynamic.encode(section.items, forKey: SectionKey(section.key))
        }
    }

    struct SectionKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ key: String) { stringValue = key }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    /// Every failure here is a skip rather than a throw: a section the server shaped wrong must
    /// cost that section, never the rest of the lecture.
    private static func sweep(
        _ raw: [String: AnyJSON], skipping typed: Set<String>
    ) -> [SubjectSection] {
        raw.compactMap { key, value in
            guard !typed.contains(key), case .array(let rows) = value else { return nil }
            let order = SectionCatalogue.fieldOrder(for: key)
            let items: [SubjectItem] = rows.compactMap { row in
                switch row {
                case .object(let record):
                    let fields = record.compactMap { label, value -> SubjectField? in
                        guard let text = value.text else { return nil }
                        return SubjectField(label: label, value: text)
                    }
                    guard !fields.isEmpty else { return nil }
                    // Catalogue order first, then anything it does not name, alphabetically — so
                    // a record reads name-then-detail rather than in dictionary order, which is
                    // random.
                    return .record(fields.sorted { left, right in
                        let l = order.firstIndex(of: left.label) ?? Int.max
                        let r = order.firstIndex(of: right.label) ?? Int.max
                        return l == r ? left.label < right.label : l < r
                    })
                case .string, .number, .bool:
                    // `themes` and `watchOut` are lists of bare strings, not records.
                    guard let text = row.text else { return nil }
                    return .text(text)
                case .array, .null:
                    return nil
                }
            }
            return items.isEmpty ? nil : SubjectSection(key: key, items: items)
        }
    }
}

/// One label and one value inside a subject section's record.
public struct SubjectField: Equatable, Sendable {
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// One entry in a subject section: either a record of labelled fields or a bare string.
///
/// An enum rather than a record with a sentinel label, so a view cannot forget the bare-string
/// case: `themes` and `watchOut` arrive as lists of plain strings, and the compiler makes every
/// switch say what it does with them.
public enum SubjectItem: Equatable, Sendable, Encodable {
    case text(String)
    case record([SubjectField])

    /// Written as the server wrote it: a bare string, or an object of label to value.
    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .text(let value):
            var single = encoder.singleValueContainer()
            try single.encode(value)
        case .record(let fields):
            var keyed = encoder.container(keyedBy: NoteSections.SectionKey.self)
            for field in fields {
                try keyed.encode(field.value, forKey: NoteSections.SectionKey(field.label))
            }
        }
    }
}

/// A note section the client has no typed shape for.
///
/// **Why this is generic rather than twenty named fields.** The six subject templates emit twenty
/// different keys between them, each a list of records of labelled text (or, for `themes` and
/// `watchOut`, a list of bare strings). Twenty bespoke types would be twenty chances to miss one.
/// The server validates against a closed list of keys, so a new one needs a change on both sides
/// there — but the client should not depend on being updated in step. A key it does not know must
/// still reach the reader, under a derived heading, rather than be dropped with nothing on screen
/// saying so.
public struct SubjectSection: Equatable, Sendable {
    /// The JSON key exactly as the server wrote it, e.g. `workedExamples`.
    public let key: String
    /// One entry per record or bare string, in the order the server wrote them. Record fields are
    /// in catalogue order.
    public let items: [SubjectItem]

    public init(key: String, items: [SubjectItem]) {
        self.key = key
        self.items = items
    }
}

/// A JSON value of a shape this build does not know ahead of time.
///
/// Deliberately minimal: the only question asked of it is "can this be rendered as text", so
/// nested objects and nulls resolve to nil rather than being modelled.
enum AnyJSON: Decodable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([AnyJSON])
    case object([String: AnyJSON])
    case null

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([AnyJSON].self) { self = .array(value) }
        else if let value = try? container.decode([String: AnyJSON].self) { self = .object(value) }
        else { self = .null }
    }

    /// Numbers and booleans are rendered, not dropped — `complexity` legitimately carries both.
    /// A whole number prints without a trailing `.0`, because "3" is what the lecture said.
    /// A list of text becomes one line per item: the server's `steps`, `positions`, `evidence` and
    /// `curves` are string arrays inside records, and dropping them would keep a worked example's
    /// question and answer while losing its working. Empty text is nil, since a label over
    /// nothing is a heading with nothing under it.
    var text: String? {
        let rendered: String?
        switch self {
        case .string(let value): rendered = value
        case .bool(let value): rendered = value ? "true" : "false"
        case .number(let value):
            rendered = value == value.rounded() && abs(value) < 1e15
                ? String(Int(value)) : String(value)
        case .array(let items):
            let lines = items.compactMap { item -> String? in
                if case .array = item { return nil }
                return item.text
            }
            rendered = lines.isEmpty ? nil : lines.joined(separator: "\n")
        case .object, .null: rendered = nil
        }
        guard let rendered, !rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return rendered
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
