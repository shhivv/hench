import Foundation
import HostKit
import LocalAuthentication
import Security

/// Where secret inputs written as `keychain:service/account` are read from.
public protocol SecretStore: Sendable {
    /// The generic password for `service` and `account`. Errors never contain the secret.
    func password(service: String, account: String) throws -> String
}

/// Generic passwords from the login Keychain, read without showing any prompt.
public struct KeychainSecrets: SecretStore {
    /// Services the host refuses to read: its own credentials (API keys, sign-in tokens) are never task inputs.
    public let refusedServicePrefixes: [String]

    /// Refuses services starting with any of these prefixes, so tasks cannot read the host's own items: those it makes
    /// now, and those it keeps under the names they were saved with (the Claude API key and the link's key).
    public init(refusedServicePrefixes: [String] = ["com.hench.", "com.thirdhand.", "com.aero.claude", "com.aero.link."]) {
        self.refusedServicePrefixes = refusedServicePrefixes
    }

    /// The generic password for `service` and `account`, without ever prompting.
    public func password(service: String, account: String) throws -> String {
        if refusedServicePrefixes.contains(where: { service.lowercased().hasPrefix($0.lowercased()) }) {
            throw HostError(.policyDenied, "Hench's own Keychain items cannot be used as task inputs")
        }
        // A prompt would appear while a task runs unattended, so fail instead.
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationContext as String: context,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let text = String(data: data, encoding: .utf8) else {
                throw HostError(.secretUnavailable, "The Keychain item is not text")
            }
            return text
        case errSecItemNotFound:
            throw HostError(.secretUnavailable, "No Keychain item for service \(service) and account \(account)")
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            throw HostError(.secretUnavailable, "The Keychain item needs approval that cannot be asked for now")
        default:
            throw HostError(.secretUnavailable, "The Keychain could not be read (OSStatus \(status))")
        }
    }
}

/// A `keychain:service/account` reference. The account is after the last slash, since services
/// are sometimes URL-like and accounts rarely contain one.
struct KeychainReference: Equatable {
    static let prefix = "keychain:"

    var service: String
    var account: String

    init?(_ text: String) {
        guard text.hasPrefix(Self.prefix) else { return nil }
        let body = text.dropFirst(Self.prefix.count)
        guard let slash = body.lastIndex(of: "/") else { return nil }
        service = String(body[..<slash])
        account = String(body[body.index(after: slash)...])
        guard !service.isEmpty, !account.isEmpty else { return nil }
    }
}
