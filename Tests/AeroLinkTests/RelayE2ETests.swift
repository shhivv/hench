import CryptoKit
import Foundation
import XCTest
@testable import AeroLink

// The end-to-end encryption and the relay's formats, against docs/aero-relay.md. Unqualified names (NoiseInitiator,
// RelayE2EChannel…) are the iPhone app's copy of RelayE2E.swift, which this test target compiles from Mobile/ (see
// Phone/); `AeroLink.` names are the Mac's copy. The expected bytes were computed independently by
// Relay/scripts/check-vectors.mjs (Node's crypto), which also checks the official Noise test vector.
final class RelayE2ETests: XCTestCase {
    // MARK: Noise

    /// The official cacophony test vector for Noise_NK_25519_ChaChaPoly_SHA256, through the Mac's copy on both sides.
    func testNoiseMatchesTheOfficialNKVector() throws {
        let prologue = Data(hex: "4a6f686e2047616c74")
        let macStatic = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(hex: "4a3acbfdb163dec651dfa3194dece676d437029c62a408b4c5ea9114246e4893"))
        var phone = AeroLink.NoiseInitiator(
            remoteStatic: macStatic.publicKey, prologue: prologue,
            ephemeral: try .init(rawRepresentation: Data(hex: "893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a")))
        var mac = AeroLink.NoiseResponder(
            staticKey: macStatic, prologue: prologue,
            ephemeral: try .init(rawRepresentation: Data(hex: "bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b")))
        let messages: [(String, String)] = [
            ("4c756477696720766f6e204d69736573", "ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c79448134d00711fdb390a0d178fa008f6d47d2891e5ea18ae136c3b4c23ac384efb0"),
            ("4d757272617920526f746862617264", "95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f1448088438ea16e3701bc0d77744f117bee22451c9afa7f4cdbbcff00c04a8ee0913c88"),
            ("462e20412e20486179656b", "a62de29ce27cb80245d440d986ed816c156e9d757d7008df2198b0"),
            ("4361726c204d656e676572", "174a35f11c689f4530d7208618e0564ae12f2f50ba8eb4df5382ff"),
            ("4a65616e2d426170746973746520536179", "337e475ebb8eae60f91974c4e455a5af38d1d8628d1803b160d60442874b0a1777"),
            ("457567656e2042f6686d20766f6e2042617765726b", "047e80e060b7bb08b53c5a23dfe9920cae135b9d1dc6302fc475003062723700366346ac9d"),
        ]
        let message1 = try phone.writeMessage1(payload: Data(hex: messages[0].0))
        XCTAssertEqual(message1.hex, messages[0].1)
        XCTAssertEqual(try mac.readMessage1(message1).hex, messages[0].0)
        let written = try mac.writeMessage2(payload: Data(hex: messages[1].0))
        var macSession = written.session
        XCTAssertEqual(written.message.hex, messages[1].1)
        let read = try phone.readMessage2(written.message)
        var phoneSession = read.session
        XCTAssertEqual(read.payload.hex, messages[1].0)
        XCTAssertEqual(phoneSession.handshakeHash.hex, "2efa38a9c7c93ac98f3a097af25c2f58b9e7673787717bc27e98827118c2c1a5")
        XCTAssertEqual(macSession.handshakeHash, phoneSession.handshakeHash)
        for (index, (payload, ciphertext)) in messages.dropFirst(2).enumerated() {
            if index % 2 == 0 {
                XCTAssertEqual(try phoneSession.encrypt(Data(hex: payload)).hex, ciphertext)
                XCTAssertEqual(try macSession.decrypt(Data(hex: ciphertext)).hex, payload)
            } else {
                XCTAssertEqual(try macSession.encrypt(Data(hex: payload)).hex, ciphertext)
                XCTAssertEqual(try phoneSession.decrypt(Data(hex: ciphertext)).hex, payload)
            }
        }
    }

    /// docs/aero-relay.md's vectors: the phone's copy talking to the Mac's copy, frame by frame.
    func testAerosHandshakeAndFramesMatchTheDocument() throws {
        let macID = "6f1c8b0e-3a4d-4f5b-9c2e-7d8a1b2c3d4e"
        let macStatic = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(sequence: 0x00))
        XCTAssertEqual(RelayE2E.base64url(macStatic.publicKey.rawRepresentation), "j0DFrbaPJWJK5bIU6nZ6bslNgp09e14a0bpvPiE4KF8")

        var phone = NoiseInitiator(remoteStatic: macStatic.publicKey, prologue: RelayE2E.prologue(macID: macID),
                                   ephemeral: try .init(rawRepresentation: Data(sequence: 0x20)))
        var mac = AeroLink.NoiseResponder(staticKey: macStatic, prologue: AeroLink.RelayE2E.prologue(macID: macID),
                                          ephemeral: try .init(rawRepresentation: Data(sequence: 0x40)))
        let frame1 = Data([RelayE2E.Kind.handshakeInitiation]) + (try phone.writeMessage1())
        XCTAssertEqual(frame1.hex, "01358072d6365880d1aeea329adf9121383851ed21a28e3b75e965d0d2cd16625433d6c3305745d89384f74ed59508b958")
        XCTAssertEqual(try mac.readMessage1(Data(frame1.dropFirst())), Data())
        let (reply, macNoise) = try mac.writeMessage2()
        let frame2 = Data([AeroLink.RelayE2E.Kind.handshakeResponse]) + reply
        XCTAssertEqual(frame2.hex, "0279a631eede1bf9c98f12032cdeadd0e7a079398fc786b88cc846ec89af85a51a0b5d4df82b5343df72362dc8f7638f0b")
        let (_, phoneNoise) = try phone.readMessage2(Data(frame2.dropFirst()))
        XCTAssertEqual(phoneNoise.handshakeHash.hex, "e217b587d4042d3c9032f89f015800329c6b47f576738703b477b6f8e90e1569")
        XCTAssertEqual(macNoise.handshakeHash, phoneNoise.handshakeHash)

        var phoneChannel = RelayE2EChannel(phoneNoise, maxMessage: 1 << 20)
        var macChannel = AeroLink.RelayE2EChannel(macNoise, maxMessage: 1 << 20)
        let ping = Data(#"{"type":"ping","id":"1"}"#.utf8)
        let frame3 = try phoneChannel.seal(ping)
        XCTAssertEqual(frame3.map(\.hex), ["03cbda2e3d84d2d5c30c904538d4172e2e05feec10a4c5d8b924878dca322ad1f018f8b0a983ce40d3"])
        XCTAssertEqual(try macChannel.open(frame3[0]), .message(ping, wantsAck: false))
        let answer = Data(#"{"type":"result","id":"1","ok":true,"data":{"at":0}}"#.utf8)
        let frame4 = try macChannel.seal(answer)
        XCTAssertEqual(frame4.map(\.hex), [
            "036aa878ae31903b6fe7383b7025f99f820e8c4545675f947a2c08d9dde9a4f414f79482a55ca4413e57b356e9ebe6994f929959d40862b143802adac386e165eb27839a52",
        ])
        XCTAssertEqual(try phoneChannel.open(frame4[0]), .message(answer, wantsAck: false))

        // "abc" wanting an ack, in fragments of two bytes; then the phone's ack.
        let frame5 = try macChannel.seal(Data("abc".utf8), wantsAck: true, fragment: 2)
        XCTAssertEqual(frame5.map(\.hex), ["04303de589f3d52b0c420952494198ffb49ec2", "054fa2fb455d04e75ad89f522e254996cd7d"])
        XCTAssertEqual(try phoneChannel.open(frame5[0]), .partial)
        XCTAssertEqual(try phoneChannel.open(frame5[1]), .message(Data("abc".utf8), wantsAck: true))
        let frame6 = try phoneChannel.ack()
        XCTAssertEqual(frame6.hex, "06f0dbb9b415b2da7aecea2a97235865d8")
        XCTAssertEqual(try macChannel.open(frame6), .ack)
    }

    func testAPhoneWithTheWrongKeyOrChangedBytesGetsNothing() throws {
        let macID = "mac-1"
        let mac = Curve25519.KeyAgreement.PrivateKey()
        let stranger = Curve25519.KeyAgreement.PrivateKey()

        // The phone pinned another key: the Mac cannot read its first message.
        var misled = NoiseInitiator(remoteStatic: stranger.publicKey, prologue: RelayE2E.prologue(macID: macID))
        var responder = AeroLink.NoiseResponder(staticKey: mac, prologue: AeroLink.RelayE2E.prologue(macID: macID))
        XCTAssertThrowsError(try responder.readMessage1(try misled.writeMessage1())) { XCTAssertEqual($0 as? AeroLink.NoiseError, .decryptFailed) }

        // Someone answering for the Mac without its key (the relay, say): the phone refuses the answer.
        var phone = NoiseInitiator(remoteStatic: mac.publicKey, prologue: RelayE2E.prologue(macID: macID))
        let first = try phone.writeMessage1()
        var impostor = AeroLink.NoiseResponder(staticKey: stranger, prologue: AeroLink.RelayE2E.prologue(macID: macID))
        XCTAssertThrowsError(try impostor.readMessage1(first))
        let forged = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation + Data(count: 16)
        XCTAssertThrowsError(try phone.readMessage2(forged)) { XCTAssertEqual($0 as? NoiseError, .decryptFailed) }

        // Another Mac id in the prologue: the same keys, but the handshake fails.
        var elsewhere = NoiseInitiator(remoteStatic: mac.publicKey, prologue: RelayE2E.prologue(macID: "mac-2"))
        var real = AeroLink.NoiseResponder(staticKey: mac, prologue: AeroLink.RelayE2E.prologue(macID: macID))
        XCTAssertThrowsError(try real.readMessage1(try elsewhere.writeMessage1()))

        // After the handshake: a changed byte (the kind byte too), a replay, or a dropped frame is refused.
        var (phoneChannel, macChannel) = try Self.pair(macID: macID, mac: mac)
        let frames = try phoneChannel.seal(Data("one".utf8)) + phoneChannel.seal(Data("two".utf8))
        var changed = frames[0]
        changed[changed.count - 1] ^= 0x01
        XCTAssertThrowsError(try macChannel.open(changed))
        for kind in [RelayE2E.Kind.fragment, RelayE2E.Kind.messageWantingAck, RelayE2E.Kind.ack] {
            var relabelled = frames[0]
            relabelled[relabelled.startIndex] = kind
            XCTAssertThrowsError(try macChannel.open(relabelled), "a message relabelled as kind \(kind)")
        }
        XCTAssertEqual(try macChannel.open(frames[0]), .message(Data("one".utf8), wantsAck: false))
        XCTAssertThrowsError(try macChannel.open(frames[0]), "a replayed frame")
        let three = try phoneChannel.seal(Data("three".utf8))
        XCTAssertThrowsError(try macChannel.open(three[0]), "a frame after a dropped one")
    }

    func testLongMessagesTravelInFragmentsAndLiveFramesAreAcknowledged() throws {
        var (phone, mac) = try Self.pair(macID: "mac-1", mac: Curve25519.KeyAgreement.PrivateKey())
        let long = Data((0..<2_500_000).map { UInt8($0 % 251) })
        let frames = try mac.seal(long, wantsAck: true)
        XCTAssertEqual(frames.map { $0[0] }, [0x04, 0x04, 0x05])
        XCTAssertTrue(frames.allSatisfy { $0.count <= 1 + RelayE2E.maxFragment + 16 })
        XCTAssertEqual(try phone.open(frames[0]), .partial)
        XCTAssertEqual(try phone.open(frames[1]), .partial)
        XCTAssertEqual(try phone.open(frames[2]), .message(long, wantsAck: true))
        XCTAssertEqual(try mac.open(try phone.ack()), .ack)
        XCTAssertEqual(try mac.seal(Data()).count, 1, "an empty message is one frame")

        var (small, sender) = try Self.pair(macID: "mac-1", mac: Curve25519.KeyAgreement.PrivateKey(), phoneMax: 10)
        XCTAssertThrowsError(try small.open(try sender.seal(Data(count: 11))[0])) { XCTAssertEqual($0 as? NoiseError, .tooLong) }
    }

    /// A phone's channel and the Mac's, after a handshake.
    private static func pair(macID: String, mac: Curve25519.KeyAgreement.PrivateKey,
                             phoneMax: Int = 1 << 25) throws -> (RelayE2EChannel, AeroLink.RelayE2EChannel) {
        var phone = NoiseInitiator(remoteStatic: mac.publicKey, prologue: RelayE2E.prologue(macID: macID))
        var responder = AeroLink.NoiseResponder(staticKey: mac, prologue: AeroLink.RelayE2E.prologue(macID: macID))
        _ = try responder.readMessage1(try phone.writeMessage1())
        let (reply, macNoise) = try responder.writeMessage2()
        let (_, phoneNoise) = try phone.readMessage2(reply)
        return (RelayE2EChannel(phoneNoise, maxMessage: phoneMax), AeroLink.RelayE2EChannel(macNoise, maxMessage: 1 << 25))
    }

    // MARK: Relay formats

    func testPairingTicketsCredentialsAndChallengeAnswersMatchTheDocument() throws {
        XCTAssertEqual(RelayE2E.pairingTicket(code: "Zm9vYmFyYmF6cXV4MTIzNA"), "WtuW3FsXMGJqwttbLD_mnCYGWOdniqbsYp5ZDtd4E9A")
        XCTAssertEqual(AeroLink.RelayE2E.authorization(pairingCode: "Zm9vYmFyYmF6cXV4MTIzNA"), "Aero-Pairing WtuW3FsXMGJqwttbLD_mnCYGWOdniqbsYp5ZDtd4E9A")

        let macID = "6f1c8b0e-3a4d-4f5b-9c2e-7d8a1b2c3d4e"
        let keys = RelayKeys(signing: try .init(rawRepresentation: Data(sequence: 0x60)), agreement: .init())
        XCTAssertEqual(keys.signingPublicKey, "F0VTtFbd38aQjsqxwQH-arIeK6oGF3lbfUOmNIKZP9U")

        // The document's credential (signed elsewhere, deterministically) verifies with the Mac's key.
        let documented = "eyJkZXYiOiJkZXZpY2UtMSIsImlhdCI6MTc2NDY3MTIzNDAwMCwibWFjIjoiNmYxYzhiMGUtM2E0ZC00ZjViLTljMmUtN2Q4YTFiMmMzZDRlIiwidiI6MX0.VRzl6Ct0CJ2OzdWUyTSXutMIC8Un1sydsf5eb112y21OTQpeiYl9c2GRaWgu7gkAM7qVwnZ5D0WvJO_9VqmbDA"
        XCTAssertTrue(try Self.verify(credential: documented, with: keys))
        // One the Mac issues: CryptoKit's signatures are randomized, so check what it covers rather than its bytes.
        let issued = try keys.credential(macID: macID, deviceID: "device-1", issuedAt: 1_764_671_234_000)
        XCTAssertTrue(try Self.verify(credential: issued, with: keys))
        let payload = try XCTUnwrap(RelayE2E.base64urlDecode(String(issued.split(separator: ".")[0])))
        XCTAssertEqual(String(decoding: payload, as: UTF8.self), #"{"dev":"device-1","iat":1764671234000,"mac":"6f1c8b0e-3a4d-4f5b-9c2e-7d8a1b2c3d4e","v":1}"#)
        XCTAssertFalse(try Self.verify(credential: issued, with: RelayKeys.generate()))

        let nonce = "q3Xh0d0vYb8m4l1j7k2p9s5t6u0w3x8y1z4a7b2c5d0"
        let text = Data(RelayKeys.challengeText(macID: macID, nonce: nonce).utf8)
        let documentedAnswer = "_NlnNGJCbo9oOjdNVU6TPEN-fP59z1CBs1k7HfkmV-PVGtbPnoX0I8JnVgvjpV-SpHwgS8EQDYEW-ONanuLCBQ"
        XCTAssertTrue(keys.signing.publicKey.isValidSignature(try XCTUnwrap(RelayE2E.base64urlDecode(documentedAnswer)), for: text))
        let answer = try XCTUnwrap(RelayE2E.base64urlDecode(try keys.answer(challenge: nonce, macID: macID)))
        XCTAssertTrue(keys.signing.publicKey.isValidSignature(answer, for: text))
    }

    private static func verify(credential: String, with keys: RelayKeys) throws -> Bool {
        let parts = credential.split(separator: ".").map(String.init)
        let payload = try XCTUnwrap(RelayE2E.base64urlDecode(parts[0]))
        let signature = try XCTUnwrap(RelayE2E.base64urlDecode(parts[1]))
        return keys.signing.publicKey.isValidSignature(signature, for: Data(RelayKeys.credentialPrefix.utf8) + payload)
    }

    func testEnvelopesMatchTheDocument() {
        XCTAssertEqual(RelayEnvelope.encode(RelayEnvelope.data, 0x0102_0304, Data([0xAA, 0xBB])).hex, "0201020304aabb")
        XCTAssertEqual(RelayEnvelope.encode(RelayEnvelope.close, 7, RelayEnvelope.closeBody(code: 4403, reason: "revoked")).hex,
                       "030000000711337265766f6b6564")
        let decoded = RelayEnvelope.decode(RelayEnvelope.encode(RelayEnvelope.open, 0xFFFF_FFFF, Data([1])))
        XCTAssertEqual(decoded?.kind, RelayEnvelope.open)
        XCTAssertEqual(decoded?.conn, 0xFFFF_FFFF)
        XCTAssertEqual(decoded?.body, Data([1]))
        XCTAssertNil(RelayEnvelope.decode(Data([2, 0, 0, 0])))
        XCTAssertEqual(RelayEnvelope.parseClose(RelayEnvelope.closeBody(code: 4502, reason: "mac disconnected")).code, 4502)
        XCTAssertLessThanOrEqual(RelayEnvelope.closeBody(code: 1000, reason: String(repeating: "é", count: 100)).count, 125)
    }

    func testRelayURLs() throws {
        let relay = try XCTUnwrap(URL(string: "wss://relay.example.com/"))
        XCTAssertEqual(RelayE2E.phoneURL(relay: relay, macID: "6f1c8b0e-3a4d")?.absoluteString, "wss://relay.example.com/v1/phone/6f1c8b0e-3a4d")
        XCTAssertEqual(AeroLink.RelayE2E.macURL(relay: relay, macID: "6f1c8b0e-3a4d")?.absoluteString, "wss://relay.example.com/v1/mac/6f1c8b0e-3a4d")
        XCTAssertNil(RelaySettings.configuredURL(environment: ["AERO_RELAY_URL": "off"], defaults: .init(suiteName: UUID().uuidString)!))
        XCTAssertNil(RelaySettings.configuredURL(environment: ["AERO_RELAY_URL": "https://relay.example.com"], defaults: .init(suiteName: UUID().uuidString)!))
        XCTAssertEqual(RelaySettings.configuredURL(environment: ["AERO_RELAY_URL": "ws://127.0.0.1:8787"], defaults: .init(suiteName: UUID().uuidString)!),
                       URL(string: "ws://127.0.0.1:8787"))
        XCTAssertEqual(RelaySettings.configuredURL(environment: [:], defaults: .init(suiteName: UUID().uuidString)!), RelaySettings.defaultURL)
    }

    /// The phone and the Mac must speak the same end-to-end protocol: they share one file, copied.
    func testThePhoneAndTheMacShareOneEndToEndFile() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let mac = try Data(contentsOf: root.appendingPathComponent("Sources/AeroLink/RelayE2E.swift"))
        let phone = try Data(contentsOf: root.appendingPathComponent("Mobile/modules/aero-socket/ios/RelayE2E.swift"))
        XCTAssertEqual(mac, phone, "copy Sources/AeroLink/RelayE2E.swift to Mobile/modules/aero-socket/ios/ (or back)")
    }

    // MARK: Keychain

    /// Makes, reads back and removes keys in a keychain item of the test's own. Runs only with AERO_KEYCHAIN_TESTS=1, so
    /// ordinary test runs never touch the keychain.
    func testKeysAreKeptInTheKeychainAndReadBack() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERO_KEYCHAIN_TESTS"] == "1", "set AERO_KEYCHAIN_TESTS=1 to run")
        let service = "Aero Link Relay Test \(UUID().uuidString)"
        defer { RelayKeys.remove(service: service) }
        let made = try RelayKeys.loadOrCreate(service: service)
        let again = try RelayKeys.loadOrCreate(service: service)
        XCTAssertEqual(made.signingPublicKey, again.signingPublicKey)
        XCTAssertEqual(made.agreementPublicKey, again.agreementPublicKey)
        RelayKeys.remove(service: service)
        XCTAssertNotEqual(try RelayKeys.loadOrCreate(service: service).agreementPublicKey, made.agreementPublicKey)
    }
}

extension Data {
    init(hex: String) {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self.init(bytes)
    }

    /// 32 bytes counting up from `start`.
    init(sequence start: UInt8) {
        self.init((0..<32).map { start + UInt8($0) })
    }

    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
