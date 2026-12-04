import CryptoKit
import Foundation
import Security

/// The Mac's TLS identity for Hench Link: a P-256 key in the login keychain and a self-signed certificate for it.
/// Phones pin the certificate's fingerprint from the pairing code, so no certificate authority is involved and
/// no other certificate is accepted.
public struct LinkIdentity: @unchecked Sendable {
    public let identity: SecIdentity
    /// The certificate, DER.
    public let certificate: Data

    /// SHA-256 of the certificate's DER, base64url without padding: what the pairing code carries.
    public var fingerprint: String { Self.fingerprint(of: certificate) }

    public static func fingerprint(of der: Data) -> String { Base64URL.encode(Data(SHA256.hash(data: der))) }

    static let label = "Aero Link"
    static let keyTag = Data("com.aero.link.key".utf8)

    /// The identity kept in the keychain, made the first time. A certificate whose key is gone is replaced, which
    /// changes the fingerprint (phones pair again); a locked keychain is an error to retry, never a reason to replace.
    public static func loadOrCreate() throws -> LinkIdentity {
        switch copyCertificate() {
        case .success(let certificate):
            if let identity = identity(for: certificate) {
                return LinkIdentity(identity: identity, certificate: SecCertificateCopyData(certificate) as Data)
            }
            remove()
        case .failure(let failure) where failure.status == errSecItemNotFound:
            remove()
        case .failure(let failure):
            throw LinkError.identity("The keychain could not be read (\(failure.status))")
        }
        return try create()
    }

    private static func copyCertificate() -> Result<SecCertificate, OSStatusError> {
        var item: CFTypeRef?
        let query: [CFString: Any] = [kSecClass: kSecClassCertificate, kSecAttrLabel: label, kSecReturnRef: true,
                                      kSecMatchLimit: kSecMatchLimitOne]
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let item, CFGetTypeID(item) == SecCertificateGetTypeID() else {
            return .failure(OSStatusError(status: status == errSecSuccess ? errSecItemNotFound : status))
        }
        return .success(item as! SecCertificate)
    }

    private static func identity(for certificate: SecCertificate) -> SecIdentity? {
        var identity: SecIdentity?
        return SecIdentityCreateWithCertificate(nil, certificate, &identity) == errSecSuccess ? identity : nil
    }

    private static func create() throws -> LinkIdentity {
        var error: Unmanaged<CFError>?
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256, kSecAttrLabel: label,
            kSecPrivateKeyAttrs: [kSecAttrIsPermanent: true, kSecAttrLabel: label, kSecAttrApplicationTag: keyTag] as [CFString: Any],
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw LinkError.identity("No key could be made: \(error?.takeRetainedValue().localizedDescription ?? "unknown error")")
        }
        let der = try SelfSignedCertificate.make(key: key, commonName: label)
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
            throw LinkError.identity("The certificate made was not valid")
        }
        let status = SecItemAdd([kSecClass: kSecClassCertificate, kSecValueRef: certificate, kSecAttrLabel: label] as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else {
            throw LinkError.identity("The certificate could not be kept in the keychain (\(status))")
        }
        guard let identity = identity(for: certificate) else { throw LinkError.identity("The keychain has no key for the certificate") }
        return LinkIdentity(identity: identity, certificate: der)
    }

    /// Removes the certificate and its key, so the next start makes new ones (and phones must pair again).
    public static func remove() {
        SecItemDelete([kSecClass: kSecClassCertificate, kSecAttrLabel: label] as CFDictionary)
        SecItemDelete([kSecClass: kSecClassKey, kSecAttrApplicationTag: keyTag] as CFDictionary)
    }
}

struct OSStatusError: Error {
    let status: OSStatus
}

/// A minimal X.509 v3 certificate, self-signed with ECDSA P-256 and SHA-256. Nothing reads its names or dates:
/// phones accept it by fingerprint alone.
enum SelfSignedCertificate {
    static func make(key: SecKey, commonName: String, now: Date = Date()) throws -> Data {
        guard let publicKey = SecKeyCopyPublicKey(key),
              let point = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else {
            throw LinkError.identity("The key has no public half")
        }
        let algorithm = DER.sequence(DER.oid("1.2.840.10045.4.3.2"))  // ecdsa-with-SHA256
        let name = DER.sequence(DER.set(DER.sequence(DER.oid("2.5.4.3"), DER.utf8(commonName))))
        let publicKeyInfo = DER.sequence(
            DER.sequence(DER.oid("1.2.840.10045.2.1"), DER.oid("1.2.840.10045.3.1.7")),  // id-ecPublicKey, prime256v1
            DER.bitString(point)
        )
        var serial = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        serial[0] &= 0x7F
        serial[0] |= 0x01
        let validity = DER.sequence(DER.utcTime(now.addingTimeInterval(-86_400)), DER.utcTime(now.addingTimeInterval(20 * 365 * 86_400)))
        let toBeSigned = DER.sequence(
            DER.explicit(0, DER.integer(Data([2]))),  // v3
            DER.integer(serial), algorithm, name, validity, name, publicKeyInfo
        )
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, toBeSigned as CFData, &error) as Data? else {
            throw LinkError.identity("The certificate could not be signed: \(error?.takeRetainedValue().localizedDescription ?? "unknown error")")
        }
        return DER.sequence(toBeSigned, algorithm, DER.bitString(signature))
    }
}

/// Just enough DER to write a certificate.
enum DER {
    static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        var out = Data([tag])
        out.append(length(content.count))
        out.append(content)
        return out
    }

    static func length(_ count: Int) -> Data {
        guard count >= 0x80 else { return Data([UInt8(count)]) }
        var bytes: [UInt8] = []
        var remaining = count
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func sequence(_ parts: Data...) -> Data { tlv(0x30, parts.reduce(Data(), +)) }
    static func set(_ parts: Data...) -> Data { tlv(0x31, parts.reduce(Data(), +)) }
    static func explicit(_ number: UInt8, _ content: Data) -> Data { tlv(0xA0 | number, content) }
    static func utf8(_ text: String) -> Data { tlv(0x0C, Data(text.utf8)) }
    static func bitString(_ bytes: Data) -> Data { tlv(0x03, Data([0]) + bytes) }

    /// A non-negative integer from big-endian bytes.
    static func integer(_ bytes: Data) -> Data {
        var trimmed = Data(bytes.drop { $0 == 0 })
        if trimmed.isEmpty { trimmed = Data([0]) }
        if trimmed[trimmed.startIndex] & 0x80 != 0 { trimmed.insert(0, at: 0) }
        return tlv(0x02, trimmed)
    }

    static func oid(_ dotted: String) -> Data {
        let arcs = dotted.split(separator: ".").compactMap { UInt64($0) }
        precondition(arcs.count >= 2, "an object identifier has at least two arcs")
        var body = Data(base128(arcs[0] * 40 + arcs[1]))
        for arc in arcs.dropFirst(2) { body.append(contentsOf: base128(arc)) }
        return tlv(0x06, body)
    }

    private static func base128(_ value: UInt64) -> [UInt8] {
        var bytes = [UInt8(value & 0x7F)]
        var remaining = value >> 7
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0x7F) | 0x80, at: 0)
            remaining >>= 7
        }
        return bytes
    }

    static func utcTime(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return tlv(0x17, Data(formatter.string(from: date).utf8))
    }
}
