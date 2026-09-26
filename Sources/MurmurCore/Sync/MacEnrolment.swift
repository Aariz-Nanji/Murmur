import CryptoKit
import Foundation
import MurmurKit
import Security

/// Registers this Mac with the backend once, and remembers the key.
///
/// The iPhone's `DeviceEnrolment` and `KeychainStore`, restated for a target that cannot import
/// them: the iOS app is an Xcode project outside this package, so there is no shared module to put
/// them in and no way for this to be a call rather than a copy. What is shared is the thing that
/// actually has to agree — the **base URL** and the API itself, both in MurmurKit — so the two
/// devices can only disagree about where their own key is filed, which is a per-device question
/// anyway.
///
/// A Mac's key is its own. Registering here does not affect the phone, and signing out here does
/// not sign the phone out.
public enum MacEnrolment {

    /// The project's stable production alias, not a deployment-specific URL.
    ///
    /// A `murmur-<hash>-<scope>.vercel.app` host is pinned to one build for ever, so an app
    /// carrying one keeps talking to whatever was deployed the day it was written. This alias
    /// always resolves to the current production deployment. Identical to the phone's on purpose:
    /// a Mac talking to a different deployment would put its classes in a library the user's
    /// phone cannot see, which is the one outcome this whole task exists to avoid.
    public static let baseURL = URL(string: "https://murmur-api-six.vercel.app")!

    private static let account = "device-key"
    /// This app's own service, not the phone's. The Keychain item is per-application anyway; a
    /// distinct service name keeps the two legible in Keychain Access.
    private static let service = "com.aariznanji.murmur.macos"

    public static var deviceKey: String? { read(account) }
    public static var isEnrolled: Bool { deviceKey != nil }

    /// Which account this Mac is signed in to, in a form that is safe to write to disk.
    ///
    /// Stamped onto every outbox entry so that a class recorded for one account cannot be drained
    /// into another's library after a disconnect-and-reconnect — see `QueuedCapture.account`.
    ///
    /// **A digest, never the key.** The outbox is plain JSON in Application Support; putting the
    /// bearer credential in it would file "can read every lecture" beside the lectures, which is
    /// precisely why the key is in the Keychain in the first place. SHA-256, truncated to 16 hex
    /// characters: this only ever has to distinguish one account from another on one Mac, and 64
    /// bits is far past the point where two keys collide.
    ///
    /// Nil when signed out, which `belongsTo` reads as "nobody may send these" rather than as
    /// "anybody may".
    public static var accountFingerprint: String? {
        guard let deviceKey else { return nil }
        let digest = SHA256.hash(data: Data(deviceKey.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The bootstrap secret is typed by the user once, during setup, and is never stored — it
    /// gates registration only. Keeping it out of the Keychain means a stolen Mac cannot be used
    /// to enrol further devices.
    public static func enrol(name: String, bootstrapSecret: String) async throws {
        let registration = try await MurmurAPIClient.register(
            name: name, baseURL: baseURL, bootstrapSecret: bootstrapSecret
        )
        // Returned exactly once; if this write fails the key is gone for good, so it happens
        // before anything else can throw.
        try save(registration.key, for: account)
    }

    public static func signOut() {
        delete(account)
    }

    // MARK: - Keychain

    /// The device key is a bearer credential: anyone holding it can read every capture.
    /// `UserDefaults` is a plist in the app container, readable from a backup — so it goes here.
    private static func save(_ value: String, for account: String) throws {
        // Delete first: SecItemAdd fails with errSecDuplicateItem rather than overwriting.
        SecItemDelete(query(for: account) as CFDictionary)

        var attributes = query(for: account)
        attributes[kSecValueData as String] = Data(value.utf8)
        // `AfterFirstUnlock` rather than `WhenUnlocked`, so a drain that runs while the screen is
        // locked — which on a Mac left recording a class is the normal case — can still read it.
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            // The status code, never the value.
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private static func read(_ account: String) -> String? {
        var attributes = query(for: account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func delete(_ account: String) {
        SecItemDelete(query(for: account) as CFDictionary)
    }

    private static func query(for account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
