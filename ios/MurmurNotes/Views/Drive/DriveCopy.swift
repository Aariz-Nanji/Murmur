import Foundation
import MurmurKit

// Every sentence on the Drive screens lives in MurmurKit's `DriveExportText`, where the copy
// tests read it. What is left here is the iPhone's mapping from a thrown error to one of those
// sentences.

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
