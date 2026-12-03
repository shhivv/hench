import Foundation
import Security

enum KeychainHelper {
    /// An Anthropic API key for Aero's own planner on the Claude API (development; the shipping app signs its
    /// requests through the Aero backend instead).
    private static let claudeKeyItem: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.aero.claude",
        kSecAttrAccount as String: "api-key",
    ]

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            "Keychain error \(status): \(SecCopyErrorMessageString(status, nil) as String? ?? "Unknown error")"
        }
    }

    private static func save(_ data: Data, to query: [String: Any]) throws {
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    private static func read(_ query: [String: Any]) -> (OSStatus, Data?) {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        return (status, result as? Data)
    }

    static func saveClaudeKey(_ key: String) throws {
        try save(Data(key.utf8), to: claudeKeyItem)
    }

    static func claudeKey() -> String? {
        let (status, data) = read(claudeKeyItem)
        guard status == errSecSuccess, let data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    static func deleteClaudeKey() {
        SecItemDelete(claudeKeyItem as CFDictionary)
    }
}
