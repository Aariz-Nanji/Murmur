import Foundation

/// What the Library says when it is not simply showing lectures.
///
/// In D every state is carried by words first; the outline, rim, chip and banner repeat them. So
/// the words live here, where a test can reach them, and the Mac's views only draw.
public enum LibraryStateText {

    // MARK: - Counts and headings

    public static func lectureCount(_ count: Int) -> String {
        switch count {
        case ..<1: return "No lectures"
        case 1: return "1 lecture"
        default: return "\(count) lectures"
        }
    }

    /// The Home title: "Lectures" for the whole library, the folder's name inside a folder.
    public static func homeTitle(folderName: String?) -> String {
        guard let folderName, !folderName.isEmpty else { return "Lectures" }
        return folderName
    }

    /// The label over the in-progress strip, or nil when nothing is in progress.
    public static func inProgressHeading(count: Int) -> String? {
        switch count {
        case ..<1: return nil
        case 1: return "Still being written up"
        default: return "Still being written up · \(count)"
        }
    }

    public static let unfiled = "Unfiled"
    public static let allLectures = "All lectures"
    public static let foldersHeading = "Folders"
    /// Under the sidebar when there are no folders. Folders are made on the phone today.
    public static let noFolders = "Make folders on your phone and they show up here."

    // MARK: - Empty

    public static func emptyTitle(folderName: String?) -> String {
        guard let folderName, !folderName.isEmpty else { return "No lectures yet." }
        return "No lectures in \(folderName) yet."
    }

    public static let emptyBody = "Record one on this Mac or on your phone and it will show up here."

    // MARK: - When something did not load

    public struct Failure: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case notConnected, offline, unreachable
        }

        public let kind: Kind
        public let title: String
        public let body: String
        /// The one button. "Connect this Mac…" opens Settings; "Try again" retries the load.
        public let action: String
    }

    public static let connectAction = "Connect this Mac…"
    public static let retryAction = "Try again"

    /// The lecture list (or the folder list) did not load.
    ///
    /// `isNotConnected` is the Mac's own knowledge that it has never been registered; it is not
    /// inferred from the message. Offline is read from the system's own sentence, which is the
    /// only signal that survives being flattened into a string.
    public static func failure(message: String, isNotConnected: Bool) -> Failure {
        if isNotConnected {
            return Failure(
                kind: .notConnected,
                title: "This Mac is not connected to Murmur yet",
                body: "Recordings made here wait on this Mac until it is connected. "
                    + "Lectures from your phone show up once it is.",
                action: connectAction
            )
        }
        if message.localizedCaseInsensitiveContains("appears to be offline") {
            return Failure(
                kind: .offline,
                title: "You're offline.",
                body: "Uploads and new notes wait until you're back.",
                action: retryAction
            )
        }
        return Failure(kind: .unreachable, title: "Can't reach Murmur", body: message, action: retryAction)
    }

    /// One lecture did not open. The lists beside it keep what they have.
    public static func lectureFailure(message: String, isNotConnected: Bool) -> Failure {
        let general = failure(message: message, isNotConnected: isNotConnected)
        guard general.kind == .unreachable else { return general }
        return Failure(
            kind: .unreachable, title: "Couldn't open this lecture", body: message, action: retryAction)
    }

    // MARK: - A note that failed

    public struct NoteFailure: Equatable, Sendable {
        public let title: String
        public let body: String
    }

    public static let readTranscriptAction = "Read the transcript"

    /// The banner above a note whose last generation gave up.
    ///
    /// Names the reason, the date of the note that was kept, and that the transcript is safe, and
    /// promises the last only when there is a transcript.
    public static func noteFailure(
        reason: String, hasNotes: Bool, keptNoteDate: Date?, hasTranscript: Bool,
        calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent
    ) -> NoteFailure {
        var sentences: [String] = []
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let ends = trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?")
            sentences.append(ends ? trimmed : trimmed + ".")
        }

        if hasNotes, let keptNoteDate {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate("dMMMM")
            let day = formatter.string(from: keptNoteDate)
            sentences.append(
                hasTranscript
                    ? "These are the notes from \(day), and the transcript is safe."
                    : "These are the notes from \(day).")
        } else if hasTranscript {
            sentences.append("The transcript is safe.")
        }

        return NoteFailure(
            title: hasNotes
                ? "The new version of these notes didn't generate."
                : "The notes for this lecture didn't generate.",
            body: sentences.joined(separator: " ")
        )
    }

    // MARK: - The reading pane

    public static let notesNotWritten = "Notes haven't been written yet."
    public static let noteTab = "Note"
    public static let transcriptTab = "Transcript"
    public static let transcriptHeading = "Transcript"

    /// Regenerate never fires twice: while a version is on its way the button says so.
    public static func regenerateTitle(isRunning: Bool, hasNotes: Bool) -> String {
        guard isRunning else { return "Regenerate" }
        return hasNotes ? "Already regenerating" : "Already writing notes"
    }
}
