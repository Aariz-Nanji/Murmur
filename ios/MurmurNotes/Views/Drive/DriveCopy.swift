import Foundation
import MurmurKit

/// The few sentences the iPhone's Drive screens need that `DriveExportText` does not have yet.
///
/// Every other word on these screens comes from `DriveExportText`, in MurmurKit, where the copy
/// tests can read it. These are here, in one place, rather than scattered through the views, so
/// that moving them into MurmurKit (requested in the W4 hand-over) is one cut and paste. They
/// follow the same rules: what happens now, nothing promised beyond it, counts and named stages
/// rather than percentages.
enum DriveCopy {

    /// Spoken while the connection is being read. Never shown as text.
    static let checking = "Checking Google Drive"

    /// The settings row that reopens a run in progress, with its "37 of 214" as the value.
    static let exportInProgressRow = "Exporting to Drive"

    /// Re-exporting writes into the same Doc rather than adding a copy (decision 4).
    static let bulkUpdatesInPlace = "Lectures already in Drive are updated in their existing Docs, so exporting again does not make copies."
    static let singleUpdatesInPlace = "Already exported here. Exporting again updates the same Doc."

    /// Map mode's choice for every Murmur folder without a Drive folder of its own. The server
    /// takes one `unmapped` value per run, so this is one choice rather than one per folder.
    static let unpairedHeading = "Folders with no Drive folder"
    static let createForEach = "Make a Drive folder for each"

    /// The destination chooser's heading over the Drive folders Murmur already has access to.
    static let knownFoldersHeading = "Folders Murmur can add to"

    /// The pairing sheet's line for a folder with no pairing: where its lectures go by default.
    static func unpairedExplanation(defaultFolderName: String) -> String {
        "Not paired. Its lectures go to \(defaultFolderName) unless you choose otherwise when exporting."
    }

    /// Before a default folder exists there is nowhere for an unpaired folder to go.
    static let unpairedNoDefault = "Not paired."

    /// Where a folder is made when there is no default folder yet.
    static let myDrive = "My Drive"

    static let cancel = "Cancel"
    static let stayConnected = "Stay connected"

    /// VoiceOver values and hints.
    static let expanded = "Expanded"
    static let collapsed = "Collapsed"
    static let opensGoogleHint = "Opens Google in a secure browser sheet"
    static let opensPickerHint = "Opens Google's folder picker"
}

/// One sentence for any error a Drive call can throw.
///
/// The server's sentences are shown as sent (`DriveExportText.display`), a `409` reads its code's
/// sentence, and an unconfigured deployment gets the closed table's `not_configured` sentence
/// rather than `APIError`'s generic one, which names an environment variable.
enum DriveErrorText {
    static func describe(_ error: any Error) -> String {
        if let drive = error as? DriveAPIError {
            return drive.errorDescription ?? DriveExportText.message(for: .unknown)
        }
        if let api = error as? APIError {
            switch api {
            case .notConfigured:
                return DriveExportText.message(for: .notConfigured)
            case .rejected:
                // "The server rejected this recording: not_found" is the capture pipeline's
                // wording, and wrong here. A missing folder or run is what it means on these routes.
                return DriveExportText.message(for: .unknown)
            default:
                return api.localizedDescription
            }
        }
        return error.localizedDescription
    }

    static func isNotConfigured(_ error: any Error) -> Bool {
        if case .notConfigured = error as? APIError { return true }
        return false
    }
}
