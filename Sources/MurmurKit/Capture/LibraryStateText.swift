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
    public static let noFolders = "Make folders on your phone. They show up here with their colours."

    /// Under the Home title while the lecture list is on its way.
    public static let loadingSubtitle = "Loading lectures…"

    // MARK: - The in-progress strip

    /// The line under a strip card's segments. Once the transcript is on the server it can be
    /// read while the notes are written, and the line says so.
    public static func stripLine(words: String, transcriptReady: Bool) -> String {
        transcriptReady ? "\(words) The transcript is ready to read now." : words
    }

    /// The same line for a recording that has not left this Mac.
    public static func localStripLine(words: String) -> String {
        guard let first = words.first else { return "Saved on this Mac" }
        return "Saved on this Mac · \(first.lowercased())\(words.dropFirst())"
    }

    public static let readTranscriptShort = "Read transcript"

    // MARK: - The sidebar's status card

    public struct SidebarStatus: Equatable, Sendable {
        public let title: String
        public let detail: String
        /// A filled dot when everything is in order, a hollow one otherwise.
        public let isReady: Bool
    }

    /// "Ready" over the privacy line, or what is wrong over where recordings wait meanwhile.
    public static func sidebarStatus(_ kind: Failure.Kind?, privacyLine: String) -> SidebarStatus {
        let waiting = "Classes wait on this Mac."
        switch kind {
        case nil: return SidebarStatus(title: "Ready", detail: privacyLine, isReady: true)
        case .offline?: return SidebarStatus(title: "Offline", detail: waiting, isReady: false)
        case .notConnected?: return SidebarStatus(title: "Not connected", detail: waiting, isReady: false)
        case .unreachable?: return SidebarStatus(title: "Can't reach Murmur", detail: waiting, isReady: false)
        }
    }

    // MARK: - The folder list did not load

    public struct FoldersFailure: Equatable, Sendable {
        public let title: String
        public let body: String
        public let showsRetry: Bool
    }

    public static func foldersFailure(message: String, isNotConnected: Bool) -> FoldersFailure {
        let general = failure(message: message, isNotConnected: isNotConnected)
        switch general.kind {
        case .notConnected:
            return FoldersFailure(
                title: "No folders yet", body: "Folders arrive once this Mac is connected.",
                showsRetry: false)
        case .offline:
            return FoldersFailure(
                title: "Couldn't load folders", body: "You're offline. All lectures still works.",
                showsRetry: true)
        case .unreachable:
            return FoldersFailure(
                title: "Couldn't load folders",
                body: "\(sentence(message)) All lectures still works.", showsRetry: true)
        }
    }

    private static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "The server didn't answer." }
        let ends = trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?")
        return ends ? trimmed : trimmed + "."
    }

    // MARK: - Empty

    public static func emptyTitle(folderName: String?) -> String {
        guard let folderName, !folderName.isEmpty else { return "No lectures yet." }
        return "No lectures in \(folderName) yet."
    }

    public static let emptyBody = "Record one on this Mac or on your phone and it will show up here."

    /// Beside an empty folder's slot: where filing happens today.
    public static let emptyFolderHint =
        "Lectures are filed on your phone. To move one here, open it there and choose the folder."
    public static let showAllLectures = "Show all lectures"

    /// The two tiles on the first-run panel: how a recording starts on this Mac.
    public static let firstRunOffer = "When a Zoom, Teams or Meet call starts, Murmur offers to record it."
    public static let firstRunManual = "Missed one? Choose Start recording in the menu bar."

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
        /// A second paragraph: what still works meanwhile.
        public let detail: String?
        /// A second, quieter button, or nil.
        public let secondaryAction: String?

        public init(
            kind: Kind, title: String, body: String, action: String,
            detail: String? = nil, secondaryAction: String? = nil
        ) {
            self.kind = kind
            self.title = title
            self.body = body
            self.action = action
            self.detail = detail
            self.secondaryAction = secondaryAction
        }
    }

    public static let connectAction = "Connect this Mac…"
    public static let retryAction = "Try again"
    /// The short form the boards use on a panel that names the failure itself.
    public static let retryShort = "Retry"
    public static let openSettingsAction = "Open Settings › Sync & Drive"

    /// The lecture list (or the folder list) did not load.
    ///
    /// `isNotConnected` is the Mac's own knowledge that it has never been registered; it is not
    /// inferred from the message. Offline is read from the system's own sentence, which is the
    /// only signal that survives being flattened into a string.
    public static func failure(message: String, isNotConnected: Bool) -> Failure {
        if isNotConnected {
            return Failure(
                kind: .notConnected,
                title: "This Mac is not connected to Murmur",
                body: "Register it in Settings to see your library here. "
                    + "You'll need the setup key you used for your phone.",
                action: connectAction,
                detail: "Recording and dictation work now. Recordings wait on this Mac and "
                    + "upload for notes once it's connected."
            )
        }
        if message.localizedCaseInsensitiveContains("appears to be offline") {
            return Failure(
                kind: .offline,
                title: "You're offline.",
                body: "New notes, transcripts and Regenerate come back when you reconnect. "
                    + "Recording and dictation work as usual.",
                action: retryAction
            )
        }
        return Failure(
            kind: .unreachable, title: "Can't reach Murmur", body: message, action: retryShort,
            detail: "Recording and dictation still work, and finished classes wait on this Mac "
                + "until the server is back.",
            secondaryAction: openSettingsAction
        )
    }

    /// One lecture did not open. The lists beside it keep what they have.
    ///
    /// The title names the lecture when its card is known: `Couldn't open "Integration by parts"`.
    public static func lectureFailure(
        message: String, isNotConnected: Bool, title: String? = nil
    ) -> Failure {
        let general = failure(message: message, isNotConnected: isNotConnected)
        guard general.kind == .unreachable else { return general }
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Failure(
            kind: .unreachable,
            title: name.isEmpty ? "Couldn't open this lecture" : "Couldn't open \u{201C}\(name)\u{201D}",
            body: "\(sentence(message)) The lectures on the left are still here; only this note "
                + "couldn't be fetched.",
            action: retryShort)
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

    /// The dashed card that stands where a note will be, or above a note being replaced.
    public struct Pending: Equatable, Sendable {
        public let title: String
        public let body: String
    }

    /// No notes yet. `transcriptReady` is whether the transcript has reached the server.
    public static func notesPending(transcriptReady: Bool) -> Pending {
        transcriptReady
            ? Pending(
                title: "Notes haven't been written yet",
                body: "The transcript is complete and readable now. The notes appear here when "
                    + "they're ready; you don't need to keep this open.")
            : Pending(
                title: "Not on your Murmur server yet",
                body: "This lecture is still on its way from the device that recorded it. The "
                    + "transcript and notes appear here once it arrives; there's nothing to do "
                    + "on this Mac.")
    }

    /// A new version is being written while the earlier notes stay on the page.
    public static func newVersionComing(keptNoteStamp: String?) -> Pending {
        let reading = keptNoteStamp.map { "You're reading the notes from \($0). " } ?? ""
        return Pending(
            title: "A new version is coming.",
            body: reading + "They stay here until the new version replaces them; you don't need "
                + "to keep this open.")
    }

    public static let marksHeading = "Marks"
    public static func markCount(_ count: Int) -> String { count == 1 ? "1 mark" : "\(count) marks" }
    public static let noteTab = "Note"
    public static let transcriptTab = "Transcript"
    public static let transcriptHeading = "Transcript"

    /// Regenerate never fires twice: while a version is on its way the button says so.
    public static func regenerateTitle(isRunning: Bool, hasNotes: Bool) -> String {
        guard isRunning else { return "Regenerate" }
        return hasNotes ? "Already regenerating" : "Already writing notes"
    }
}
