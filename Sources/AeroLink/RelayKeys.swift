import CryptoKit
import Foundation
import Security

/// The Mac's two keys for the relay, made once:
/// - `signing` (Ed25519) proves to the relay that a connection is this Mac, and signs the credentials phones show it.
/// - `agreement` (X25519) is the Mac's static key for the end-to-end handshake. Phones pin its public half from the
///   pairing code, as they pin the TLS certificate's fingerprint on the local network.
///
/// They are kept in the login keychain, beside the Link's TLS identity, not in a file: whoever holds them can be this
/// Mac to every paired phone (the agreement key) and to the relay (the signing key), so they get the same protection as
/// the TLS key, which does the same job on the local network: encrypted at rest under the user's login, and readable
/// without a prompt only by the app that made them.
public struct RelayKeys: @unchecked Sendable {
    public let signing: Curve25519.Signing.PrivateKey
    public let agreement: Curve25519.KeyAgreement.PrivateKey

    public init(signing: Curve25519.Signing.PrivateKey, agreement: Curve25519.KeyAgreement.PrivateKey) {
        self.signing = signing
        self.agreement = agreement
    }

    public static func generate() -> RelayKeys {
        RelayKeys(signing: Curve25519.Signing.PrivateKey(), agreement: Curve25519.KeyAgreement.PrivateKey())
    }

    /// The Ed25519 public key, base64url: what the relay registers for this Mac's id.
    public var signingPublicKey: String { RelayE2E.base64url(signing.publicKey.rawRepresentation) }
    /// The X25519 public key, base64url: the pairing link's `k`.
    public var agreementPublicKey: String { RelayE2E.base64url(agreement.publicKey.rawRepresentation) }

    // MARK: Signing

    /// The text the Mac signs to answer the relay's challenge.
    static func challengeText(macID: String, nonce: String) -> String { "aero-relay/1 mac-auth\n\(macID)\n\(nonce)" }

    func answer(challenge nonce: String, macID: String) throws -> String {
        RelayE2E.base64url(try signing.signature(for: Data(Self.challengeText(macID: macID, nonce: nonce).utf8)))
    }

    static let credentialPrefix = "aero-relay/1 device-credential\n"

    /// A device credential: `<payload>.<signature>`, both base64url. The payload is JSON naming this Mac, the device and
    /// when it was issued; the signature covers `credentialPrefix` followed by the payload's bytes.
    func credential(macID: String, deviceID: String, issuedAt: Int64) throws -> String {
        let payload: [String: Any] = ["v": 1, "mac": macID, "dev": deviceID, "iat": issuedAt]
        let bytes = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let signature = try signing.signature(for: Data(Self.credentialPrefix.utf8) + bytes)
        return "\(RelayE2E.base64url(bytes)).\(RelayE2E.base64url(signature))"
    }

    // MARK: Keychain

    public static let keychainService = "Aero Link Relay"
    static let keychainAccount = "keys"

    private struct Stored: Codable {
        var v = 1
        var signing: String
        var agreement: String
    }

    /// The keys kept in the keychain, made the first time. A locked or unreadable keychain is an error to retry later,
    /// never a reason to make new keys (that would orphan this Mac's registration at the relay and every pairing).
    public static func loadOrCreate(service: String = keychainService) throws -> RelayKeys {
        var item: CFTypeRef?
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: keychainAccount,
                                      kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data {
            guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.v == 1,
                  let signing = RelayE2E.base64urlDecode(stored.signing), let agreement = RelayE2E.base64urlDecode(stored.agreement) else {
                throw LinkError.identity("The relay keys in the keychain could not be read")
            }
            return RelayKeys(signing: try Curve25519.Signing.PrivateKey(rawRepresentation: signing),
                             agreement: try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: agreement))
        }
        guard status == errSecItemNotFound else { throw LinkError.identity("The keychain could not be read (\(status))") }
        let keys = generate()
        let stored = Stored(signing: RelayE2E.base64url(keys.signing.rawRepresentation),
                            agreement: RelayE2E.base64url(keys.agreement.rawRepresentation))
        let add: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: keychainAccount,
                                    kSecAttrLabel: service, kSecValueData: try JSONEncoder().encode(stored)]
        let added = SecItemAdd(add as CFDictionary, nil)
        if added == errSecDuplicateItem { return try loadOrCreate(service: service) }
        guard added == errSecSuccess else { throw LinkError.identity("The relay keys could not be kept in the keychain (\(added))") }
        return keys
    }

    /// Removes the keys, so the next start makes new ones (and phones must pair again).
    public static func remove(service: String = keychainService) {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: keychainAccount] as CFDictionary)
    }
}

/// Where this Mac's relay is.
public struct RelaySettings: Sendable {
    /// The relay's base URL, `wss://…` (or `ws://…` for one running locally).
    public var url: URL
    public var keys: RelayKeys

    public init(url: URL, keys: RelayKeys) {
        self.url = url
        self.keys = keys
    }

    /// The company's relay, once it is deployed (see Relay/README.md). Until then a Mac uses a relay only when one is
    /// configured, and Aero Link stays on the local network otherwise.
    public static let defaultURL: URL? = nil

    /// `AERO_RELAY_URL` in the environment, else the `AeroRelayURL` user default, else `defaultURL`. `off` turns the
    /// relay off.
    public static func configuredURL(environment: [String: String] = ProcessInfo.processInfo.environment,
                                     defaults: UserDefaults = .standard) -> URL? {
        let text = environment["AERO_RELAY_URL"] ?? defaults.string(forKey: "AeroRelayURL")
        if text == "off" { return nil }
        if let text, !text.isEmpty {
            guard let url = URL(string: text), url.scheme == "wss" || url.scheme == "ws", url.host != nil else { return nil }
            return url
        }
        return defaultURL
    }
}
