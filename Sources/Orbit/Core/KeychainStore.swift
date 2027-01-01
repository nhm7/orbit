import Foundation
import Security

enum KeychainLoadResult: Equatable, Sendable {
    case found(String)
    case notFound
    case failure(OSStatus)
}

/// Lightweight macOS Keychain wrapper for storing OAuth credentials and tokens securely.
/// Uses `SecItemUpdate` before falling back to `SecItemAdd` so an update failure never wipes existing tokens.
enum KeychainStore {
    private static let service = "dev.nhm7.orbit.gdrive"

    @discardableResult
    static func save(_ value: String, account: String) -> Bool {
        saveStatus(value, account: account) == errSecSuccess
    }

    static func saveStatus(_ value: String, account: String) -> OSStatus {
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
            return errSecSuccess
        }
        if updateStatus != errSecItemNotFound {
            OrbitLogger.shared.log(.warning, category: "Keychain", "Failed to update '\(account)' (status \(updateStatus))")
            return updateStatus
        }

        var addAttributes = matchQuery
        addAttributes[kSecValueData as String] = data
        addAttributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addAttributes as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let retryStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttributes as CFDictionary)
            if retryStatus == errSecSuccess { return errSecSuccess }
            OrbitLogger.shared.log(.warning, category: "Keychain", "Failed to update '\(account)' after duplicate race (status \(retryStatus))")
            return retryStatus
        }
        if addStatus != errSecSuccess {
            OrbitLogger.shared.log(.warning, category: "Keychain", "Failed to store '\(account)' (status \(addStatus))")
            return addStatus
        }
        return errSecSuccess
    }

    static func loadResult(account: String) -> KeychainLoadResult {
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
            return .notFound
        }
        guard status == errSecSuccess else {
            OrbitLogger.shared.log(.warning, category: "Keychain", "Failed to read '\(account)' (status \(status))")
            return .failure(status)
        }
        guard let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            OrbitLogger.shared.log(.warning, category: "Keychain", "Invalid UTF-8 data stored for '\(account)'")
            return .failure(errSecDecode)
        }
        return .found(value)
    }

    static func load(account: String) -> String? {
        if case .found(let value) = loadResult(account: account) {
            return value
        }
        return nil
    }

    @discardableResult
    static func delete(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return true
        }
        OrbitLogger.shared.log(.warning, category: "Keychain", "Failed to delete '\(account)' (status \(status))")
        return false
    }
}
