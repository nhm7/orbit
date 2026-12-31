import Foundation
import Security

/// Lightweight macOS Keychain wrapper for storing OAuth credentials and tokens securely.
/// Uses `SecItemUpdate` before falling back to `SecItemAdd` so an update failure never wipes existing tokens.
enum KeychainStore {
    private static let service = "dev.nhm7.orbit.gdrive"

    @discardableResult
    static func save(_ value: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let updateAttributes: [String: Any] = [
            kSecValueData as String: data
        ]
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus != errSecItemNotFound {
            OrbitLogger.shared.log(.warning, category: "Keychain", "Failed to update '\(account)' (status \(updateStatus))")
            return false
        }

        var addAttributes = matchQuery
        addAttributes[kSecValueData as String] = data
        addAttributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addAttributes as CFDictionary, nil)
        if addStatus != errSecSuccess {
            OrbitLogger.shared.log(.warning, category: "Keychain", "Failed to store '\(account)' (status \(addStatus))")
            return false
        }
        return true
    }

    static func load(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            OrbitLogger.shared.log(.warning, category: "Keychain", "Failed to read '\(account)' (status \(status))")
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
