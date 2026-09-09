import Foundation
import MurmurKit
import UIKit

/// Registers this iPhone with the backend once, and remembers the key.
enum DeviceEnrolment {

    static let baseURL = URL(string: "https://murmur-o3nawvgfs-aariz-2230s-projects.vercel.app")!
    private static let account = "device-key"

    static var deviceKey: String? { KeychainStore.read(account) }
    static var isEnrolled: Bool { deviceKey != nil }

    /// The bootstrap secret is typed by the user once, during setup, and is never stored — it
    /// gates registration only. Keeping it out of the Keychain means a stolen phone cannot be
    /// used to enrol further devices.
    ///
    /// `@MainActor` because the default value for `name` reads `UIDevice.current`, which the
    /// Swift 6 SDK isolates to the main actor; a plain `nonisolated` function cannot evaluate a
    /// main-actor-isolated default argument. This is only ever called from SwiftUI action
    /// handlers (Task 11), which already run on the main actor, so the isolation costs nothing.
    @MainActor
    static func enrol(name: String = UIDevice.current.name, bootstrapSecret: String) async throws {
        let registration = try await MurmurAPIClient.register(
            name: name, baseURL: baseURL, bootstrapSecret: bootstrapSecret
        )
        // Returned exactly once; if this write fails the key is gone for good, so it happens
        // before anything else can throw.
        try KeychainStore.save(registration.key, for: account)
    }

    static func signOut() {
        KeychainStore.delete(account)
    }
}
