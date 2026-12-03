import CryptoKit
import Foundation

// End-to-end encryption between a phone and its Mac, through the relay. This file is shared, byte for byte, by the Mac
// (Sources/AeroLink/RelayE2E.swift) and the iPhone app (Mobile/modules/aero-socket/ios/RelayE2E.swift); a test checks
// the two copies are the same. docs/aero-relay.md defines everything here, with test vectors.
//
// The handshake is Noise NK (Noise_NK_25519_ChaChaPoly_SHA256): the phone knows the Mac's static X25519 key from the
// pairing code and sends a fresh ephemeral key; the Mac answers with its own. Afterwards each side has one ChaChaPoly
// key for sending and one for receiving, with a counter as the nonce, and every frame is authenticated. The relay sees
// only the ephemeral public keys and ciphertext.

/// Constants and small helpers for the relay path.
enum RelayE2E {
    static let noiseProtocolName = "Noise_NK_25519_ChaChaPoly_SHA256"

    /// Binds the handshake to this protocol and this Mac.
    static func prologue(macID: String) -> Data { Data("aero-link-e2e/1\n\(macID)".utf8) }

    /// The first byte of every frame between a phone and its Mac.
    enum Kind {
        /// Phone → Mac: Noise message 1 (`-> e, es`).
        static let handshakeInitiation: UInt8 = 0x01
        /// Mac → phone: Noise message 2 (`<- e, ee`).
        static let handshakeResponse: UInt8 = 0x02
        /// A message, or the last fragment of one.
        static let message: UInt8 = 0x03
        /// A fragment of a message, more follow.
        static let fragment: UInt8 = 0x04
        /// A message (or its last fragment) whose receiver answers with an `ack`: used for live frames, so a slow
        /// phone makes the Mac skip frames rather than pile them up in the relay.
        static let messageWantingAck: UInt8 = 0x05
        /// The receiver of a `messageWantingAck` has it. The body is the encryption of nothing.
        static let ack: UInt8 = 0x06
    }

    /// Plaintext bytes in one frame; a longer message is split into fragments. A frame is then at most
    /// 1 + 1,000,000 + 16 bytes, which fits the relay's 1 MiB frame limit with its 5-byte envelope.
    static let maxFragment = 1_000_000

    /// The ticket a phone shows the relay to pair: derived from the pairing code, which the relay never sees.
    static func pairingTicket(code: String) -> String {
        base64url(Data(SHA256.hash(data: Data("aero-relay/1 pairing-ticket\n\(code)".utf8))))
    }

    /// The `Authorization` header a phone sends to the relay.
    static func authorization(credential: String) -> String { "Aero-Device \(credential)" }
    static func authorization(pairingCode: String) -> String { "Aero-Pairing \(pairingTicket(code: pairingCode))" }

    /// Where a phone connects for a Mac, given the relay's base URL (`wss://relay.example.com`).
    static func phoneURL(relay: URL, macID: String) -> URL? { endpoint(relay, "phone", macID) }
    /// Where the Mac connects.
    static func macURL(relay: URL, macID: String) -> URL? { endpoint(relay, "mac", macID) }

    private static func endpoint(_ relay: URL, _ role: String, _ macID: String) -> URL? {
        guard let id = macID.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-"))) else { return nil }
        var base = relay.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: "\(base)/v1/\(role)/\(id)")
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64urlDecode(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}

enum NoiseError: Error, Equatable {
    /// A handshake message of the wrong length or kind, or a call out of order.
    case badMessage
    /// Authentication failed: the wrong key, or bytes changed on the way.
    case decryptFailed
    case nonceExhausted
    /// A message longer than the receiver accepts.
    case tooLong
}

/// One direction's ChaChaPoly key and its counter. The nonce is 4 zero bytes, then the counter, little-endian.
struct NoiseCipher {
    private let key: SymmetricKey
    private(set) var nonce: UInt64 = 0

    init(key: Data) { self.key = SymmetricKey(data: key) }

    static func nonceBytes(_ counter: UInt64) -> Data {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.littleEndian) { bytes.append(contentsOf: $0) }
        return bytes
    }

    /// Ciphertext followed by the 16-byte tag.
    mutating func seal(_ plaintext: Data, ad: Data) throws -> Data {
        guard nonce < UInt64.max else { throw NoiseError.nonceExhausted }
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: ChaChaPoly.Nonce(data: Self.nonceBytes(nonce)), authenticating: ad)
        nonce += 1
        return box.ciphertext + box.tag
    }

    /// The counter moves on only when the bytes are authentic.
    mutating func open(_ sealed: Data, ad: Data) throws -> Data {
        guard nonce < UInt64.max else { throw NoiseError.nonceExhausted }
        guard sealed.count >= 16 else { throw NoiseError.decryptFailed }
        let bytes = Data(sealed)
        do {
            let box = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: Self.nonceBytes(nonce)), ciphertext: bytes.prefix(bytes.count - 16),
                                               tag: bytes.suffix(16))
            let plaintext = try ChaChaPoly.open(box, using: key, authenticating: ad)
            nonce += 1
            return plaintext
        } catch {
            throw NoiseError.decryptFailed
        }
    }
}

/// Noise's SymmetricState: the chaining key, the handshake hash, and the current key, if any.
struct NoiseSymmetricState {
    private(set) var chainingKey: Data
    private(set) var handshakeHash: Data
    private var cipher: NoiseCipher?

    init(protocolName: String) {
        let name = Data(protocolName.utf8)
        handshakeHash = name.count <= 32 ? name + Data(count: 32 - name.count) : Data(SHA256.hash(data: name))
        chainingKey = handshakeHash
    }

    mutating func mixHash(_ data: Data) {
        handshakeHash = Data(SHA256.hash(data: handshakeHash + data))
    }

    mutating func mixKey(_ inputKeyMaterial: Data) {
        let (chain, key) = Self.hkdf(chainingKey, inputKeyMaterial)
        chainingKey = chain
        cipher = NoiseCipher(key: key)
    }

    mutating func encryptAndHash(_ plaintext: Data) throws -> Data {
        guard var cipher else {
            mixHash(plaintext)
            return plaintext
        }
        let sealed = try cipher.seal(plaintext, ad: handshakeHash)
        self.cipher = cipher
        mixHash(sealed)
        return sealed
    }

    mutating func decryptAndHash(_ sealed: Data) throws -> Data {
        guard var cipher else {
            mixHash(sealed)
            return sealed
        }
        let plaintext = try cipher.open(sealed, ad: handshakeHash)
        self.cipher = cipher
        mixHash(sealed)
        return plaintext
    }

    /// The two transport keys: the first for the initiator's sending, the second for the responder's.
    func split() -> (NoiseCipher, NoiseCipher) {
        let (first, second) = Self.hkdf(chainingKey, Data())
        return (NoiseCipher(key: first), NoiseCipher(key: second))
    }

    /// Noise's HKDF with two outputs (HMAC-SHA256), which equals RFC 5869 HKDF with the chaining key as salt and no info.
    static func hkdf(_ chainingKey: Data, _ inputKeyMaterial: Data) -> (Data, Data) {
        let temporary = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: inputKeyMaterial, using: SymmetricKey(data: chainingKey))))
        let first = Data(HMAC<SHA256>.authenticationCode(for: Data([0x01]), using: temporary))
        let second = Data(HMAC<SHA256>.authenticationCode(for: first + Data([0x02]), using: temporary))
        return (first, second)
    }

    static func dh(_ privateKey: Curve25519.KeyAgreement.PrivateKey, _ publicKey: Curve25519.KeyAgreement.PublicKey) throws -> Data {
        try privateKey.sharedSecretFromKeyAgreement(with: publicKey).withUnsafeBytes { Data($0) }
    }
}

/// The phone's side of Noise NK: it knows the Mac's static key.
struct NoiseInitiator {
    private var state: NoiseSymmetricState
    private let remoteStatic: Curve25519.KeyAgreement.PublicKey
    private let ephemeral: Curve25519.KeyAgreement.PrivateKey
    private var step = 0

    init(remoteStatic: Curve25519.KeyAgreement.PublicKey, prologue: Data,
         ephemeral: Curve25519.KeyAgreement.PrivateKey = Curve25519.KeyAgreement.PrivateKey()) {
        state = NoiseSymmetricState(protocolName: RelayE2E.noiseProtocolName)
        state.mixHash(prologue)
        state.mixHash(remoteStatic.rawRepresentation)  // <- s
        self.remoteStatic = remoteStatic
        self.ephemeral = ephemeral
    }

    /// `-> e, es`: 32 bytes of ephemeral key, then the payload sealed (16 bytes for an empty one).
    mutating func writeMessage1(payload: Data = Data()) throws -> Data {
        guard step == 0 else { throw NoiseError.badMessage }
        step = 1
        let e = ephemeral.publicKey.rawRepresentation
        state.mixHash(e)
        state.mixKey(try NoiseSymmetricState.dh(ephemeral, remoteStatic))
        return e + (try state.encryptAndHash(payload))
    }

    /// `<- e, ee`, then the transport keys.
    mutating func readMessage2(_ message: Data) throws -> (payload: Data, session: NoiseSession) {
        guard step == 1, message.count >= 48 else { throw NoiseError.badMessage }
        step = 2
        let bytes = Data(message)
        let re = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes.prefix(32))
        state.mixHash(re.rawRepresentation)
        state.mixKey(try NoiseSymmetricState.dh(ephemeral, re))
        let payload = try state.decryptAndHash(Data(bytes.dropFirst(32)))
        let (send, receive) = state.split()
        return (payload, NoiseSession(sender: send, receiver: receive, handshakeHash: state.handshakeHash))
    }
}

/// The Mac's side of Noise NK, with its static key.
struct NoiseResponder {
    private var state: NoiseSymmetricState
    private let staticKey: Curve25519.KeyAgreement.PrivateKey
    private let ephemeral: Curve25519.KeyAgreement.PrivateKey
    private var remoteEphemeral: Curve25519.KeyAgreement.PublicKey?
    private var step = 0

    init(staticKey: Curve25519.KeyAgreement.PrivateKey, prologue: Data,
         ephemeral: Curve25519.KeyAgreement.PrivateKey = Curve25519.KeyAgreement.PrivateKey()) {
        state = NoiseSymmetricState(protocolName: RelayE2E.noiseProtocolName)
        state.mixHash(prologue)
        state.mixHash(staticKey.publicKey.rawRepresentation)  // <- s
        self.staticKey = staticKey
        self.ephemeral = ephemeral
    }

    /// Reads `-> e, es`. Fails when the phone used another static key for this Mac.
    mutating func readMessage1(_ message: Data) throws -> Data {
        guard step == 0, message.count >= 48 else { throw NoiseError.badMessage }
        step = 1
        let bytes = Data(message)
        let re = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes.prefix(32))
        remoteEphemeral = re
        state.mixHash(re.rawRepresentation)
        state.mixKey(try NoiseSymmetricState.dh(staticKey, re))
        return try state.decryptAndHash(Data(bytes.dropFirst(32)))
    }

    /// `<- e, ee`, then the transport keys.
    mutating func writeMessage2(payload: Data = Data()) throws -> (message: Data, session: NoiseSession) {
        guard step == 1, let remoteEphemeral else { throw NoiseError.badMessage }
        step = 2
        let e = ephemeral.publicKey.rawRepresentation
        state.mixHash(e)
        state.mixKey(try NoiseSymmetricState.dh(ephemeral, remoteEphemeral))
        let sealed = try state.encryptAndHash(payload)
        let (initiatorSends, responderSends) = state.split()
        return (e + sealed, NoiseSession(sender: responderSends, receiver: initiatorSends, handshakeHash: state.handshakeHash))
    }
}

/// After the handshake: one key each way. Transport messages have no associated data.
struct NoiseSession {
    private(set) var sender: NoiseCipher
    private(set) var receiver: NoiseCipher
    /// The same on both sides: it covers the prologue (with the Mac's id), the Mac's static key and both ephemeral keys.
    let handshakeHash: Data

    /// `ad` is authenticated but not encrypted: the frame's kind byte, for Aero's frames.
    mutating func encrypt(_ plaintext: Data, ad: Data = Data()) throws -> Data { try sender.seal(plaintext, ad: ad) }
    mutating func decrypt(_ sealed: Data, ad: Data = Data()) throws -> Data { try receiver.open(sealed, ad: ad) }
}

/// Messages over an open session, as frames: split into fragments when long, reassembled on the other side. Each
/// frame's kind byte is the associated data of its encryption, so the relay cannot change where a message ends or
/// whether it asks for an ack.
struct RelayE2EChannel {
    private var noise: NoiseSession
    private var partial = Data()
    /// The longest message this side accepts.
    let maxMessage: Int

    init(_ noise: NoiseSession, maxMessage: Int) {
        self.noise = noise
        self.maxMessage = maxMessage
    }

    var handshakeHash: Data { noise.handshakeHash }

    enum Incoming: Equatable {
        /// A whole message. `wantsAck`: answer with `ack()`.
        case message(Data, wantsAck: Bool)
        /// The other side has a message this side sent with `wantsAck`.
        case ack
        /// Part of a message; nothing to do yet.
        case partial
    }

    /// The frames for one message, in order. `fragment` is the most plaintext per frame.
    mutating func seal(_ message: Data, wantsAck: Bool = false, fragment: Int = RelayE2E.maxFragment) throws -> [Data] {
        let size = max(1, fragment)
        var frames: [Data] = []
        var offset = message.startIndex
        repeat {
            let end = min(offset + size, message.endIndex)
            let last = end == message.endIndex
            let kind = last ? (wantsAck ? RelayE2E.Kind.messageWantingAck : RelayE2E.Kind.message) : RelayE2E.Kind.fragment
            frames.append(Data([kind]) + (try noise.encrypt(Data(message[offset..<end]), ad: Data([kind]))))
            offset = end
        } while offset < message.endIndex
        return frames
    }

    mutating func ack() throws -> Data {
        Data([RelayE2E.Kind.ack]) + (try noise.encrypt(Data(), ad: Data([RelayE2E.Kind.ack])))
    }

    mutating func open(_ frame: Data) throws -> Incoming {
        guard let kind = frame.first else { throw NoiseError.badMessage }
        let body = Data(frame.dropFirst())
        switch kind {
        case RelayE2E.Kind.message, RelayE2E.Kind.messageWantingAck, RelayE2E.Kind.fragment:
            let plaintext = try noise.decrypt(body, ad: Data([kind]))
            guard partial.count + plaintext.count <= maxMessage else { throw NoiseError.tooLong }
            partial.append(plaintext)
            if kind == RelayE2E.Kind.fragment { return .partial }
            let message = partial
            partial = Data()
            return .message(message, wantsAck: kind == RelayE2E.Kind.messageWantingAck)
        case RelayE2E.Kind.ack:
            guard try noise.decrypt(body, ad: Data([kind])).isEmpty else { throw NoiseError.badMessage }
            return .ack
        default:
            throw NoiseError.badMessage
        }
    }
}
