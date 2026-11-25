import Foundation
import Network
import Observation

/// Whether this phone has a network path, for the library's offline bar.
///
/// Only a hint. A path can be "satisfied" and the server still unreachable, and the library says
/// that separately (a failed reload). What this answers is the one thing a failed request cannot:
/// "you are offline, and that is why nothing is moving" before anything has been tried.
@MainActor
@Observable
final class NetworkStatus {

    static let shared = NetworkStatus()

    private(set) var isOffline = false

    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let offline = path.status != .satisfied
            Task { @MainActor in
                NetworkStatus.shared.isOffline = offline
            }
        }
        monitor.start(queue: DispatchQueue(label: "murmur.network-status"))
    }
}
