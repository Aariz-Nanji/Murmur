import Foundation

/// What kind of thing was recorded. Mirrors the backend's `capture_type` enum exactly — a value
/// outside this set is rejected by Postgres, not merely by validation.
public enum CaptureType: String, Codable, CaseIterable, Sendable {
    case lecture, meeting, dictation
}

/// Which app produced the capture. Mirrors the backend's `capture_source` enum.
public enum CaptureSource: String, Codable, CaseIterable, Sendable {
    case ios, macos, web
}

/// One timed chunk of transcript. Times are milliseconds from the start of the recording, which
/// is what lets the detail screen scrub to a bookmark.
public struct TranscriptSegment: Codable, Equatable, Sendable {
    public let text: String
    public let startMs: Int
    public let endMs: Int

    public init(text: String, startMs: Int, endMs: Int) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
    }
}

/// A moment the user marked while recording.
public struct CaptureBookmark: Codable, Equatable, Sendable {
    public let atMs: Int
    public let label: String?

    public init(atMs: Int, label: String? = nil) {
        self.atMs = atMs
        self.label = label
    }
}

public struct TranscriptPayload: Codable, Equatable, Sendable {
    public let fullText: String
    public let segments: [TranscriptSegment]
    public let engine: String
    public let language: String

    public init(fullText: String, segments: [TranscriptSegment], engine: String, language: String = "en") {
        self.fullText = fullText
        self.segments = segments
        self.engine = engine
        self.language = language
    }

    /// What an outbox entry carries between Stop and the transcript actually existing.
    ///
    /// A placeholder, and it is only safe because nothing ever infers anything from it:
    /// `QueuedCapture.needsTranscription` is what says an entry is not ready to send, and
    /// `SyncQueue.drain` reads that flag and not this value. The empty string is deliberately
    /// indistinguishable from a silent recording's real transcript, so that nobody is tempted to
    /// use it as a signal.
    ///
    /// `engine` is empty rather than naming a model, because no model has run.
    public static let notYetTranscribed = TranscriptPayload(
        fullText: "", segments: [], engine: ""
    )
}

/// The body of `POST /api/captures`.
///
/// `clientId` is generated on this device when recording starts and never changes — not on
/// retry, not on re-transcription. It is the identity of the capture as far as the server is
/// concerned, and the unique index behind it is what turns a resend into an update instead of a
/// duplicate lecture in the user's library.
public struct CapturePayload: Codable, Equatable, Sendable {
    public let clientId: UUID
    public let type: CaptureType
    public var title: String
    public let startedAt: Date
    public var durationSeconds: Int
    public let source: CaptureSource
    public var transcript: TranscriptPayload
    public var bookmarks: [CaptureBookmark]

    public init(
        clientId: UUID,
        type: CaptureType,
        title: String,
        startedAt: Date,
        durationSeconds: Int,
        source: CaptureSource = .ios,
        transcript: TranscriptPayload,
        bookmarks: [CaptureBookmark] = []
    ) {
        self.clientId = clientId
        self.type = type
        self.title = title
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.source = source
        self.transcript = transcript
        self.bookmarks = bookmarks
    }

    // MARK: - Coding

    private enum CodingKeys: String, CodingKey {
        case clientId, type, title, startedAt, durationSeconds, source, transcript, bookmarks
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decode(String.self, forKey: .clientId)
        guard let uuid = UUID(uuidString: raw) else {
            throw DecodingError.dataCorruptedError(
                forKey: .clientId, in: container, debugDescription: "not a UUID"
            )
        }
        clientId = uuid
        type = try container.decode(CaptureType.self, forKey: .type)
        title = try container.decode(String.self, forKey: .title)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        durationSeconds = try container.decode(Int.self, forKey: .durationSeconds)
        source = try container.decode(CaptureSource.self, forKey: .source)
        transcript = try container.decode(TranscriptPayload.self, forKey: .transcript)
        bookmarks = try container.decodeIfPresent([CaptureBookmark].self, forKey: .bookmarks) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Lowercased explicitly: Foundation uppercases `UUID.uuidString`, and the canonical form
        // in Postgres is lowercase.
        try container.encode(clientId.uuidString.lowercased(), forKey: .clientId)
        try container.encode(type, forKey: .type)
        try container.encode(title, forKey: .title)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encode(source, forKey: .source)
        try container.encode(transcript, forKey: .transcript)
        try container.encode(bookmarks, forKey: .bookmarks)
    }

    // MARK: - Coders

    /// `Date.ISO8601FormatStyle`, not `ISO8601DateFormatter`.
    ///
    /// The formatter is a class and is not `Sendable`, so holding one in a `static let` is a
    /// hard compile error under Swift 6 strict concurrency — "may have shared mutable state".
    /// The format style is a `Sendable` value type and can be shared safely. Reaching for
    /// `nonisolated(unsafe)` here would silence the compiler by asserting something about
    /// `ISO8601DateFormatter`'s thread-safety that we have not verified.
    ///
    /// Fractional seconds are included because the on-disk queue compares encoded payloads, so a
    /// stable explicit format matters more than what the server happens to tolerate. Parsing also
    /// accepts input *without* fractional seconds, so a timestamp that has round-tripped through
    /// the API still decodes.
    private static let dateStyle = Date.ISO8601FormatStyle(
        includingFractionalSeconds: true,
        timeZone: .gmt
    )

    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(dateStyle))
        }
        return encoder
    }()

    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            guard let date = try? Date(raw, strategy: dateStyle) else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath, debugDescription: "bad ISO 8601 date: \(raw)"
                ))
            }
            return date
        }
        return decoder
    }()
}
