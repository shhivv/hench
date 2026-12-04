import CryptoKit
import Foundation
import Security
import XCTest
@testable import HenchLink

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

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("hench-link-server-\(UUID().uuidString)")
        server = LinkServer(identity: try LinkTestSupport.ephemeralIdentity(), pairing: PairingStore(directory: directory), macID: "mac-1", macName: "Test Mac")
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
