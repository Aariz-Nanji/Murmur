import Foundation
import Security

/// The device key is a bearer credential: anyone holding it can read every capture. `UserDefaults`
/// is a plist in the app container, readable from a backup — so it goes in the Keychain, with
/// `kSecAttrAccessibleAfterFirstUnlock` so background sync still works with the phone locked.
enum KeychainStore {

    static func save(_ value: String, for account: String) throws {
        let data = Data(value.utf8)
        // Delete first: SecItemAdd fails with errSecDuplicateItem rather than overwriting.
        SecItemDelete(query(for: account) as CFDictionary)

        var attributes = query(for: account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            // The status code, never the value.
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func read(_ account: String) -> String? {
        var attributes = query(for: account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) {
        SecItemDelete(query(for: account) as CFDictionary)
    }

    private static func query(for account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.aariznanji.murmurnotes",
            kSecAttrAccount as String: account,
        ]
    }
}
