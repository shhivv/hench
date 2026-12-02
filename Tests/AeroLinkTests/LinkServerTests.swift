import CryptoKit
import Foundation
import Security
import XCTest
@testable import AeroLink

/// A phone's side of the link, as the iPhone app does it: a WebSocket over TLS that trusts one certificate, by
/// fingerprint, and nothing else.
private final class PinnedClient: NSObject, URLSessionDelegate {
    let fingerprint: String
    private(set) var session: URLSession!
    private(set) var task: URLSessionWebSocketTask!
    private(set) var rejectedServer = false

    init(port: UInt16, fingerprint: String) {
        self.fingerprint = fingerprint
        super.init()
        session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        task = session.webSocketTask(with: URL(string: "wss://127.0.0.1:\(port)/v1")!)
        task.resume()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if LinkIdentity.fingerprint(of: SecCertificateCopyData(leaf) as Data) == fingerprint {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            rejectedServer = true
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    func send(_ message: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: message)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    func receive() async throws -> [String: Any] {
        guard case .string(let text) = try await task.receive(),
              let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { throw URLError(.cannotParseResponse) }
        return object
    }

    /// The next message that is not a status push.
    func result() async throws -> [String: Any] {
        while true {
            let message = try await receive()
            if message["type"] as? String == "result" { return message }
        }
    }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }
}

private final class EchoService: LinkServerDelegate, @unchecked Sendable {
    func linkServer(_ server: LinkServer, request type: String, body: [String: Any], from device: PairedDevice, connection: UUID) async throws -> Any {
        guard type == "ping" else { throw LinkError.invalid("Unknown request \(type)") }
        return ["device": device.name]
    }

    func linkServer(_ server: LinkServer, connected device: PairedDevice, connection: UUID) {}
    func linkServer(_ server: LinkServer, closed connection: UUID) {}
}

final class LinkServerTests: XCTestCase {
    private var directory: URL!
    private var server: LinkServer!
    private let service = EchoService()

    /// An identity with its key in memory only, so the test leaves nothing in any keychain.
    private func ephemeralIdentity() throws -> LinkIdentity {
        typealias Create = @convention(c) (CFAllocator?, SecCertificate, SecKey) -> Unmanaged<SecIdentity>?
        guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW),
              let symbol = dlsym(handle, "SecIdentityCreate") else { throw XCTSkip("SecIdentityCreate is not available") }
        let create = unsafeBitCast(symbol, to: Create.self)
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256]
        let key = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let der = try SelfSignedCertificate.make(key: key, commonName: "Aero Link")
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, der as CFData))
        let identity = try XCTUnwrap(create(nil, certificate, key)?.takeRetainedValue())
        return LinkIdentity(identity: identity, certificate: der)
    }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("aero-link-server-\(UUID().uuidString)")
        server = LinkServer(identity: try ephemeralIdentity(), pairing: PairingStore(directory: directory), macID: "mac-1", macName: "Test Mac")
        server.delegate = service
        server.start()
        for _ in 0..<200 where server.port == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        guard server.port != nil else { throw XCTSkip("The link could not listen on any of its ports") }
    }

    override func tearDown() async throws {
        server?.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    private let device: [String: Any] = ["id": "device-1", "name": "Test iPhone", "model": "iPhone17,1", "os": "iOS 27.2", "app_version": "1.0.0"]

    func testAPhonePairsOverPinnedTLSThenSaysHelloAndIsAnswered() async throws {
        let port = try XCTUnwrap(server.port)
        let pairing = PinnedClient(port: port, fingerprint: server.identity.fingerprint)
        defer { pairing.close() }
        try await pairing.send(["type": "pair", "id": "1", "protocol": 1, "code": server.pairing.newCode().code, "device": device])
        let paired = try await pairing.result()
        XCTAssertEqual(paired["ok"] as? Bool, true, "\(paired)")
        let data = try XCTUnwrap(paired["data"] as? [String: Any])
        let token = try XCTUnwrap(data["device_token"] as? String)
        XCTAssertEqual((data["mac"] as? [String: Any])?["name"] as? String, "Test Mac")

        let later = PinnedClient(port: port, fingerprint: server.identity.fingerprint)
        defer { later.close() }
        try await later.send(["type": "hello", "id": "1", "protocol": 1, "device_id": "device-1", "token": token])
        let hello = try await later.result()
        XCTAssertEqual(hello["ok"] as? Bool, true)
        try await later.send(["type": "ping", "id": "2"])
        let answer = try await later.result()
        XCTAssertEqual(answer["id"] as? String, "2")
        XCTAssertEqual((answer["data"] as? [String: Any])?["device"] as? String, "Test iPhone")
        try await later.send(["type": "nonsense", "id": "3"])
        let refused = try await later.result()
        XCTAssertEqual(refused["ok"] as? Bool, false)
        XCTAssertEqual((refused["error"] as? [String: Any])?["code"] as? String, "invalid_request")
    }

    func testNothingIsAnsweredBeforeHelloAndAWrongTokenIsRefused() async throws {
        let port = try XCTUnwrap(server.port)
        let stranger = PinnedClient(port: port, fingerprint: server.identity.fingerprint)
        defer { stranger.close() }
        try await stranger.send(["type": "ping", "id": "1"])
        let refused = try await stranger.result()
        XCTAssertEqual((refused["error"] as? [String: Any])?["code"] as? String, "unauthorized")

        let guesser = PinnedClient(port: port, fingerprint: server.identity.fingerprint)
        defer { guesser.close() }
        try await guesser.send(["type": "hello", "id": "1", "protocol": 1, "device_id": "device-1", "token": "guess"])
        let guessed = try await guesser.result()
        XCTAssertEqual(guessed["ok"] as? Bool, false)
    }

    func testAPhoneRefusesAnyOtherCertificate() async throws {
        let port = try XCTUnwrap(server.port)
        let pinnedElsewhere = PinnedClient(port: port, fingerprint: LinkIdentity.fingerprint(of: Data("another certificate".utf8)))
        defer { pinnedElsewhere.close() }
        do {
            try await pinnedElsewhere.send(["type": "pair", "id": "1", "code": server.pairing.newCode().code, "device": device])
            _ = try await pinnedElsewhere.receive()
            XCTFail("a phone talked to a Mac whose certificate it did not pin")
        } catch {
            XCTAssertTrue(pinnedElsewhere.rejectedServer)
        }
    }
}
