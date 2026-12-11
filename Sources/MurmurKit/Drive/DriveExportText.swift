import Foundation

/// Every sentence the Google Drive export puts on screen, for both apps.
///
/// Here rather than in the views for the reason `CaptureCardText` gives: the iOS target is not in
/// `Package.swift`, so a string inside a SwiftUI view is untested, and two platforms each holding
/// their own copy drift the first time one changes. The words come from the spec's "Client UX"
/// and "Error taxonomy and copy" sections.
///
/// The copy rules, which the tests enforce: describe what happens now and promise nothing more
/// ("never leaves" and the like are not used); progress is named stages and counts, never a
/// percentage.
///
/// Error sentences from the server are shown **as sent** (`display(_:)`). The table here is the
/// fallback for a client-side error, an empty message, or a code this build does not know.
public enum DriveExportText {

    // MARK: - Settings

    public static let groupLabel = "GOOGLE DRIVE"
    public static let connectButton = "Connect Google Drive"
    public static let connectAgain = "Connect again"
    public static let needsReconnectChip = "Can't reach Drive"
    public static let foldersInDrive = "Folders in Drive"
    public static let exportAllLectures = "Export all lectures"
    public static let disconnectButton = "Disconnect"
    public static let disconnectConfirmationTitle = "Disconnect Google Drive?"
    public static let disconnectConfirmation = "Docs already in your Drive stay there. Murmur stops adding to them."

    public static func accountRow(email: String) -> String { "Account: \(email)" }
    public static func defaultFolderRow(name: String) -> String { "Default folder: \(name)" }

    /// The connect screen's and the Settings footnote's account of what connecting does.
    public static let privacyFootnote = """
        To export, Murmur's server keeps a key from Google that lets it add files to your Drive. \
        It can see only the folders you pick and the files it creates. When you export, the server \
        reads your notes and writes them to Drive as Google Docs. Disconnect at any time here; \
        Murmur then asks Google to cancel the key. You can also remove Murmur from your Google \
        account's settings.
        """

    // MARK: - Choosing a default folder

    public static let chooseDefaultFolderTitle = "Choose a default folder"
    public static let chooseDriveFolder = "Choose a Drive folder…"
    public static let makeMurmurFolder = "Make a “Murmur” folder in My Drive"
    /// The name of the folder "Make a “Murmur” folder" creates.
    public static let murmurFolderName = "Murmur"

    // MARK: - Mac Settings and menus

    public static let settingsTab = "Drive"
    /// Settings › Drive on a Mac that has not been registered. The Library says "Register it in
    /// Settings"; here the reader is already in Settings, so this names the tab.
    public static let macNotConnectedInSettings = "This Mac is not connected to Murmur. Connect it in the Sync & Drive tab."
    public static let googleAccountSection = "Google account"
    public static let defaultFolderSection = "Default folder"
    public static let exportSection = "Export"
    public static let exportAllLecturesEllipsis = "Export all lectures…"
    public static let exportAllMenuCommand = "Export All to Google Drive…"
    public static let chooseEllipsis = "Choose…"
    public static let createEllipsis = "Create…"
    public static let exportToolbarButton = "Export"

    /// The Library sidebar's footer while a run is active.
    public static func sidebarFooter(for counts: ExportRunSummary.Counts) -> String {
        "Exporting to Drive · \(progressTitle(for: counts))"
    }

    // MARK: - The export sheet

    public static let modeMirror = "Match my folders"
    public static let modeMap = "Choose a folder for each"
    public static let includeTranscripts = "Include transcripts"
    public static let dontExportChoice = "Don't export"
    public static let driveFolderMenuItem = "Drive folder…"

    /// "Into: Murmur Notes". The disclosure chevron is the view's, not part of the string.
    public static func intoLine(_ folderName: String) -> String { "Into: \(folderName)" }

    /// A Murmur folder's pairing, in map mode: "→ Maths (Drive)".
    public static func pairedLine(driveFolderName: String) -> String { "→ \(driveFolderName) (Drive)" }

    /// An unpaired Murmur folder, which goes to the destination: "→ Murmur Notes".
    public static func unpairedLine(defaultFolderName: String) -> String { "→ \(defaultFolderName)" }

    public static func unfiledLine(defaultFolderName: String) -> String {
        "Lectures with no folder → \(defaultFolderName)"
    }

    public static func createFolderChoice(folderName: String, in parentName: String) -> String {
        "Create “\(folderName)” in \(parentName)"
    }

    public static func putInChoice(defaultFolderName: String) -> String { "Put in \(defaultFolderName)" }

    /// The primary button: "Export 214 lectures", "Export 1 lecture".
    public static func exportButton(count: Int) -> String {
        "Export \(count) \(count == 1 ? "lecture" : "lectures")"
    }

    // MARK: - A single lecture

    public static let exportToDriveMenuItem = "Export to Google Drive…"
    public static let changeEllipsis = "Change…"
    public static let exportAction = "Export"
    public static let tryAgain = "Try again"
    public static let open = "Open"

    /// The line under a lecture's title: "In Drive: Maths", or each destination when there are
    /// several. A nil name is a folder Murmur no longer has a row for. Nil when there are none.
    public static func inDriveLine(folderNames: [String?]) -> String? {
        guard !folderNames.isEmpty else { return nil }
        let names = folderNames.map { $0 ?? "a Drive folder" }
        return "In Drive: \(names.joined(separator: ", "))"
    }

    // MARK: - Progress

    public static let progressHeading = "Exporting to Google Drive"
    public static let progressFootnote = """
        Exporting continues while Murmur is open. If you close it, it carries on from where it \
        stopped next time you open Murmur.
        """
    public static let finished = "Finished"
    public static let openInDrive = "Open in Drive"
    public static let couldntExportHeading = "Couldn't export"
    public static let tryTheseAgain = "Try these again"

    public static func skippedHeading(count: Int) -> String { "Skipped (\(count))" }

    /// "37 of 214". A count, never a percentage.
    public static func progressTitle(done: Int, total: Int) -> String { "\(done) of \(total)" }

    public static func progressTitle(for counts: ExportRunSummary.Counts) -> String {
        progressTitle(done: counts.processed, total: counts.total)
    }

    /// "Done 30 · Unchanged 5 · Skipped 2 · Failed 0".
    ///
    /// The server counts unchanged lectures inside `done`. Shown side by side, that would count
    /// them twice and the four numbers would add up to more than the "37 of 214" above them, so
    /// "Done" here is the ones that were written.
    public static func countsLine(_ counts: ExportRunSummary.Counts) -> String {
        let written = max(0, counts.done - counts.unchanged)
        return "Done \(written) · Unchanged \(counts.unchanged) · Skipped \(counts.skipped) · Failed \(counts.failed)"
    }

    /// The run's stage, in words.
    public static func statusLabel(for status: ExportRunStatus) -> String {
        switch status {
        case .pending: return "Waiting to start"
        case .preparing: return "Getting folders ready"
        case .running: return "Exporting"
        case .finished: return finished
        case .pausedReconnect: return "Paused"
        case .failed: return "Stopped"
        case .cancelled: return "Cancelled"
        case .unknownValue: return "Exporting"
        }
    }

    /// What happened to one lecture's Doc.
    public static func outcomeLabel(for outcome: ExportOutcome) -> String {
        switch outcome {
        case .created, .adopted: return "Added"
        case .updated: return "Updated"
        case .unchanged: return "Unchanged"
        case .recreated: return "Added again"
        case .unknownValue: return "Done"
        }
    }

    // MARK: - Screen furniture
    //
    // Moved here from the iPhone's `DriveCopy` and the Mac's `MacDriveText`, so both apps say the
    // same thing in the same words and the copy tests can read every sentence. Where the two apps
    // had near-identical wording for one idea, the more precise one was kept for both.

    /// Spoken (iPhone) while the connection is being read.
    public static let checkingDrive = "Checking Google Drive"
    /// Shown (Mac) while the connection is being read.
    public static let checkingDriveVisible = "Checking Google Drive…"
    /// The settings row that reopens a run in progress, with its "37 of 214" as the value.
    public static let exportInProgressRow = "Exporting to Drive"

    /// Re-exporting writes into the same Doc rather than adding a copy (decision 4).
    public static let bulkUpdatesInPlace = "Lectures already in Drive are updated in their existing Docs, so exporting again does not make copies."
    public static let singleUpdatesInPlace = "Already exported here. Exporting again updates the same Doc."
    public static let reExportReplacesEdits = "Exporting a lecture again updates the same Doc in place, so changes made to that Doc in Drive are replaced."

    /// Map mode's one choice for every Murmur folder without a pairing. The server takes one
    /// `unmapped` value per run, so this is one choice rather than one per folder.
    public static let unpairedFoldersHeading = "Folders with no Drive folder"
    public static let createFolderForEach = "Make a Drive folder for each"
    /// The heading over the Drive folders Murmur already has access to.
    public static let knownFoldersHeading = "Folders Murmur can add to"
    /// My Drive's name, where a folder is made when there is no default folder yet.
    public static let myDrive = "My Drive"

    /// The pairing screen's line for a folder with no pairing.
    public static func unpairedExplanation(defaultFolderName: String) -> String {
        "Not paired. Its lectures go to \(defaultFolderName) unless you choose otherwise when exporting."
    }
    /// Before a default folder exists there is nowhere for an unpaired folder to go.
    public static let unpairedNoDefault = "Not paired."

    public static let cancel = "Cancel"
    public static let close = "Close"
    public static let stayConnected = "Stay connected"

    // Mac-only furniture.
    public static let exportFolderMenuItem = "Export Folder to Google Drive…"
    public static let connectedStatus = "Connected"
    public static let statusRowLabel = "Status"
    public static let stopExport = "Stop export"
    public static let noMurmurFolders = "No Murmur folders yet."
    public static let destinationLabel = "Destination"
    public static let modeLabel = "Folders"

    /// A folder export's progress heading, so it is clear which slice of the library is going.
    public static func folderProgressHeading(_ folderName: String) -> String {
        "Exporting “\(folderName)” to Google Drive"
    }

    // VoiceOver values and hints.
    public static let expanded = "Expanded"
    public static let collapsed = "Collapsed"
    public static let opensGoogleHint = "Opens Google in a secure browser sheet"
    public static let opensPickerHint = "Opens Google's folder picker"

    // MARK: - Errors

    /// The server's sentence when it sent one, otherwise ours.
    public static func display(_ error: ExportError) -> String {
        let sent = error.message.trimmingCharacters(in: .whitespacesAndNewlines)
        return sent.isEmpty ? fallbackMessage(for: error.code) : error.message
    }

    /// Our sentence for a code, used when the server's is unavailable. Covers `unknownValue`.
    public static func fallbackMessage(for code: ExportErrorCode) -> String {
        message(for: code)
    }

    /// The closed table's sentence for `code`, with `{name}` and `{email}` filled from our own
    /// data. Without a value the sentence is reworded rather than left with a hole in it.
    public static func message(for code: ExportErrorCode, name: String? = nil, email: String? = nil) -> String {
        switch code {
        case .notConfigured:
            return "Google Drive export isn't set up on this server yet."
        case .notConnected:
            return "Connect a Google account to export to Drive."
        case .noDefaultFolder:
            return "Choose a default Drive folder first."
        case .needsReconnect:
            return "Murmur can't reach your Google Drive any more. Connect again to carry on. Docs already exported are still in your Drive."
        case .accountMismatch:
            let from = email ?? "the connected account"
            return "That's a different Google account. Pick a folder from \(from), or disconnect and connect the other account."
        case .sessionExpired:
            return "That took too long. Try again."
        case .exportInProgress:
            return "An export is already running."
        case .destinationMissing:
            let folder = name.map { "The Drive folder “\($0)”" } ?? "The Drive folder"
            return "\(folder) can't be found. It may have been deleted or moved to the bin. Choose another folder."
        case .destinationNoAccess:
            let folder = name.map { "“\($0)”" } ?? "that folder"
            return "Murmur doesn't have permission to add files to \(folder). Pick the folder again to give access."
        case .storageFull:
            return "Your Google Drive is full, so this lecture couldn't be added."
        case .rateLimited:
            return "Google Drive asked Murmur to slow down. Try again in a few minutes."
        case .driveUnavailable:
            return "Google Drive didn't respond. Try again."
        case .notesNotReady:
            return "Notes for this lecture aren't ready yet."
        case .noNotes:
            return "This lecture has no notes to export."
        case .captureDeleted:
            return "This lecture was deleted."
        case .folderNotExported:
            return "Its folder wasn't included in this export."
        case .cancelled:
            return "Export was cancelled."
        case .unknown, .unknownValue:
            return "This lecture couldn't be exported. Try again."
        }
    }

    /// The text of a failed or skipped item's dark chip.
    public static func shortLabel(for code: ExportErrorCode) -> String {
        switch code {
        case .notConfigured: return "Not set up"
        case .notConnected: return "Not connected"
        case .noDefaultFolder: return "No folder chosen"
        case .needsReconnect: return needsReconnectChip
        case .accountMismatch: return "Other account"
        case .sessionExpired: return "Timed out"
        case .exportInProgress: return "Already running"
        case .destinationMissing: return "Folder not found"
        case .destinationNoAccess: return "No permission"
        case .storageFull: return "Drive full"
        case .rateLimited: return "Slowed down"
        case .driveUnavailable: return "No response"
        case .notesNotReady: return "Not ready"
        case .noNotes: return "No notes"
        case .captureDeleted: return "Deleted"
        case .folderNotExported: return "Folder left out"
        case .cancelled: return "Cancelled"
        case .unknown, .unknownValue: return "Couldn't export"
        }
    }
}
