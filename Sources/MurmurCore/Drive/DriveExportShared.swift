import Foundation
import MurmurKit

extension DriveSettingsModel {

    /// The one model the Drive tab, the Library window and the menu command share.
    ///
    /// The client is asked for per call, as `AppState.libraryReader` is, so registering this Mac
    /// or signing it out takes effect without rebuilding anything. `MurmurAPIClient` is both the
    /// Drive client and the library reader.
    public static let shared = DriveSettingsModel(
        api: {
            MacEnrolment.deviceKey.map { MurmurAPIClient(baseURL: MacEnrolment.baseURL, deviceKey: $0) }
        },
        library: { AppState.shared.libraryReader },
        authenticate: { url, scheme in
            // One session object per trip, held by this closure until the trip ends.
            let session = GoogleAuthSession()
            return await session.run(authorizeUrl: url, callbackScheme: scheme)
        }
    )
}

/// Mac-only sentences the Drive UI needs and `DriveExportText` does not have yet.
///
/// Kept in one place, rather than as literals in the views, so they can move into
/// `DriveExportText` (MurmurKit, owned by another workstream) in one step. Each one describes what
/// happens now and promises nothing more.
public enum MacDriveText {
    /// What re-exporting does, said on the export sheet and the single-lecture popover.
    public static let reExportNote = "Exporting a lecture again updates the same Doc in place, so changes made to that Doc in Drive are replaced."
    /// The sidebar's folder menu item for exporting one folder.
    public static let exportFolderMenuItem = "Export Folder to Google Drive…"
    /// The sheet's one choice for every Murmur folder with no pairing, in map mode.
    public static let unpairedFoldersLabel = "Folders with no Drive folder"
    public static let createForEachChoice = "Create a folder for each"
    public static let connectedStatus = "Connected"
    public static let statusLabel = "Status"
    public static let loading = "Checking Google Drive…"
    public static let cancelExport = "Stop export"
    public static let close = "Close"
    public static let cancel = "Cancel"
    public static let noFolders = "No Murmur folders yet."
    /// The Drive folders Murmur already has access to, as a menu section.
    public static let knownFolders = "Folders Murmur can use"
    public static let destinationLabel = "Destination"
    public static let modeLabel = "Folders"

    /// A folder export's progress heading, so it is clear which slice of the library is going.
    public static func folderProgressHeading(_ folderName: String) -> String {
        "Exporting “\(folderName)” to Google Drive"
    }
}
