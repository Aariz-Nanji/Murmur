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
        // The device key is what tells one account from the next.
        accountKey: { MacEnrolment.deviceKey },
        library: { AppState.shared.libraryReader },
        authenticate: { url, scheme in
            // One session object per trip, held by this closure until the trip ends.
            let session = GoogleAuthSession()
            return await session.run(authorizeUrl: url, callbackScheme: scheme)
        }
    )
}
