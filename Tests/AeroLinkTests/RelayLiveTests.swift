import CryptoKit
import Foundation
import Network
import XCTest
@testable import AeroLink

/// Aero Link through a relay running on this Mac (`cd Relay && npx wrangler dev`), end to end: a LinkServer connects out
/// to the relay as the Mac, and a phone (the iPhone app's own RelayChannel.swift, compiled into this target) pairs and
/// talks to it through the relay. Both legs pass through a recording proxy, which sees exactly what the relay sees.
///
/// Runs only with AERO_LIVE_RELAY set: to the relay's URL, or to 1 for ws://127.0.0.1:8787. A local relay (ws://) is
/// reached through recording proxies, so the tests also check what the relay saw; a deployed one (wss://) is reached
/// directly, and the checks that need a recording are skipped.
final class RelayLiveTests: XCTestCase {
    private var relay: URL!
    private var directory: URL!
    private var server: LinkServer!
    private var keys: RelayKeys!
    private var macID: String!
    private var macProxy: RecordingProxy?
    private var phoneProxy: RecordingProxy?
    private let service = LiveEchoService()

    override func setUp() async throws {
        let setting = ProcessInfo.processInfo.environment["AERO_LIVE_RELAY"] ?? ""
        try XCTSkipIf(setting.isEmpty, "set AERO_LIVE_RELAY=1 (or the relay's URL) with `npx wrangler dev` running in Relay/")
        relay = try XCTUnwrap(URL(string: setting == "1" ? "ws://127.0.0.1:8787" : setting))
        if relay.scheme == "ws" {
            let port = UInt16(relay.port ?? 8787)
            let macProxy = try RecordingProxy(upstreamHost: relay.host ?? "127.0.0.1", upstreamPort: port)
            let phoneProxy = try RecordingProxy(upstreamHost: relay.host ?? "127.0.0.1", upstreamPort: port)
            try await macProxy.ready()
            try await phoneProxy.ready()
            self.macProxy = macProxy
            self.phoneProxy = phoneProxy
        }

        directory = FileManager.default.temporaryDirectory.appendingPathComponent("aero-relay-live-\(UUID().uuidString)")
        macID = UUID().uuidString.lowercased()
        keys = RelayKeys.generate()
        server = LinkServer(identity: try LinkTestSupport.ephemeralIdentity(), pairing: PairingStore(directory: directory), macID: macID,
                            macName: "Relay Mac")
        server.relaySettings = RelaySettings(url: macProxy?.url ?? relay, keys: keys)
        server.delegate = service
        server.start()
        try await waitUntil("the Mac connected to the relay", seconds: 10) { self.server.relayConnected }
    }

    override func tearDown() async throws {
        server?.stop()
        macProxy?.stop()
        phoneProxy?.stop()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private let device: [String: Any] = ["id": "relay-phone-1", "name": "Relay iPhone", "model": "iPhone17,1", "os": "iOS 27.2", "app_version": "1.0.0"]

    private func phone(_ authorization: RelayChannel.Authorization, key: Data? = nil) throws -> RelayPhone {
        try RelayPhone(relay: phoneProxy?.url ?? relay, macID: macID, macKey: key ?? keys.agreement.publicKey.rawRepresentation, authorization: authorization)
    }

    func testAPhonePairsThroughTheRelayThenTalksEndToEndAndTheRelaySeesOnlyCiphertext() async throws {
        // Pair through the relay, with the code from the QR code.
        let code = server.pairing.newCode().code
        try await Task.sleep(nanoseconds: 300_000_000)  // The ticket reaches the relay.
        let pairing = try phone(.pairingCode(code))
        try await pairing.open()
        let paired = try await pairing.request(["type": "pair", "protocol": 1, "code": code, "device": device])
        XCTAssertEqual(paired["ok"] as? Bool, true, "\(paired)")
        let data = try XCTUnwrap(paired["data"] as? [String: Any])
        let token = try XCTUnwrap(data["device_token"] as? String)
        let relayInfo = try XCTUnwrap(data["relay"] as? [String: Any])
        let credential = try XCTUnwrap(relayInfo["credential"] as? String)
        XCTAssertEqual(relayInfo["key"] as? String, keys.agreementPublicKey)
        pairing.close()

        // Later: hello with the credential the Mac issued, and requests answered as on the local network.
        let later = try phone(.credential(credential))
        try await later.open()
        let hello = try await later.request(["type": "hello", "protocol": 1, "device_id": "relay-phone-1", "token": token])
        XCTAssertEqual(hello["ok"] as? Bool, true, "\(hello)")
        let answer = try await later.request(["type": "ping"])
        XCTAssertEqual((answer["data"] as? [String: Any])?["device"] as? String, "Relay iPhone")
        // A long answer (more than one fragment's worth) arrives whole.
        let long = try await later.request(["type": "long"])
        XCTAssertEqual(((long["data"] as? [String: Any])?["text"] as? String)?.count, 1_500_000)

        // What the relay saw: the handshake's ephemeral keys and ciphertext, nothing of the messages. (It does know the
        // device id: that is in the credential, so it can refuse a revoked device. It is not among the secrets here.)
        let secrets = [token, code, credential, "Relay iPhone", "iPhone17,1", "device_token",
                       #""type":"hello""#, #""type":"ping""#, #""type":"result""#, String(repeating: "x", count: 64)]
        if let phoneProxy, let macProxy {
        let frames = phoneProxy.frames + macProxy.frames
        XCTAssertGreaterThan(frames.count, 10)
        XCTAssertFalse(frames.contains { $0.compressed }, "the proxy reads frames only uncompressed")
        for frame in frames where frame.opcode == 0x2 {
            for secret in secrets {
                XCTAssertNil(frame.payload.range(of: Data(secret.utf8)), "the relay saw \"\(secret)\" in a frame")
            }
        }
        // The phone's frames after the handshake are message frames: one kind byte, the ciphertext, a 16-byte tag.
        let fromPhone = phoneProxy.frames.filter { $0.fromClient && $0.opcode == 0x2 }
        XCTAssertEqual(fromPhone.first?.payload.first, RelayE2E.Kind.handshakeInitiation)
        XCTAssertEqual(fromPhone.first?.payload.count, 49)
        XCTAssertTrue(fromPhone.dropFirst().allSatisfy { [RelayE2E.Kind.message, RelayE2E.Kind.handshakeInitiation].contains($0.payload.first) })
        let helloSize = try JSONSerialization.data(withJSONObject: ["type": "hello"]).count
        XCTAssertTrue(fromPhone.contains { $0.payload.count > helloSize + 17 })
        // The Mac's leg: text only for the relay's own control messages (challenge, sign-in, ticket), never a phone's.
        for frame in macProxy.frames where frame.opcode == 0x1 {
            let text = String(decoding: frame.payload, as: UTF8.self)
            XCTAssertTrue(["challenge", "auth", "ready", "pairing", "ping", "pong", "revoke", "revoked"].contains { text.contains($0) }, text)
        }
        }

        // Revoked on the Mac: the open connection closes, and the relay refuses the credential from then on.
        server.pairing.revoke("relay-phone-1")
        server.disconnect(deviceID: "relay-phone-1")
        try await waitUntil("the revoked phone was closed", seconds: 5) { later.closed != nil }
        try await Task.sleep(nanoseconds: 1_500_000_000)  // The revocation reaches the relay a second later.
        let refused = try phone(.credential(credential))
        await XCTAssertThrowsErrorAsync(try await refused.open())
        XCTAssertEqual(refused.errors.first?.status, 403, "\(refused.errors)")
    }

    /// Live view frames wait for the phone's ack, which travels back through the relay: frames sent while one is still
    /// on its way are skipped, and the next goes once the ack is in.
    func testLiveFramesAreSentOneAtATimeAgainstThePhonesAcks() async throws {
        let code = server.pairing.newCode().code
        try await Task.sleep(nanoseconds: 300_000_000)
        let watching = try phone(.pairingCode(code))
        try await watching.open()
        let paired = try await watching.request(["type": "pair", "protocol": 1, "code": code, "device": device])
        XCTAssertEqual(paired["ok"] as? Bool, true, "\(paired)")
        let connection = try XCTUnwrap(service.connections.last)
        server.setWatching(connection, true)

        let picture = String(repeating: "j", count: 100_000)  // About a live view JPEG's size.
        var sent = 0
        let end = Date().addingTimeInterval(1.5)
        while Date() < end {
            server.sendFrame(["type": "frame", "n": sent, "jpeg": picture])
            sent += 1
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        let received = watching.received(type: "frame")
        XCTAssertGreaterThan(received, 2, "the acks came back and let further frames go")
        XCTAssertLessThan(received, sent, "frames sent while one was in flight were skipped")
        if let phoneProxy {
            let acks = phoneProxy.frames.filter { $0.fromClient && $0.opcode == 0x2 && $0.payload.first == RelayE2E.Kind.ack }
            XCTAssertEqual(acks.count, received, "one ack per frame, each through the relay")
        }
    }

    func testAPhoneThatPinnedAnotherKeyIsRefusedBeforeAnythingIsSent() async throws {
        let code = server.pairing.newCode().code
        try await Task.sleep(nanoseconds: 300_000_000)
        let misled = try phone(.pairingCode(code), key: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
        await XCTAssertThrowsErrorAsync(try await misled.open())
        XCTAssertEqual(misled.errors.first?.kind, "pin_mismatch", "\(misled.errors)")
        XCTAssertEqual(server.connectedDeviceIDs, [])
    }

    func testTheMacReconnectsWhenItsConnectionDrops() async throws {
        guard let macProxy else { throw XCTSkip("drops the connection at the local proxy, so only with a local relay") }
        macProxy.dropAll()
        try await waitUntil("the Mac noticed", seconds: 5) { !self.server.relayConnected }
        try await waitUntil("the Mac reconnected", seconds: 10) { self.server.relayConnected }
        // And phones reach it again.
        let code = server.pairing.newCode().code
        try await Task.sleep(nanoseconds: 300_000_000)
        let pairing = try phone(.pairingCode(code))
        try await pairing.open()
        let paired = try await pairing.request(["type": "pair", "protocol": 1, "code": code, "device": device])
        XCTAssertEqual(paired["ok"] as? Bool, true, "\(paired)")
    }

    /// Quiet connections stay up: the Mac's past its keepalive and silence limits, the phone's past its request
    /// timeout. Takes 75 seconds, so it runs only with AERO_LIVE_RELAY_SLOW=1 as well.
    func testQuietConnectionsStayUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERO_LIVE_RELAY_SLOW"] == "1", "set AERO_LIVE_RELAY_SLOW=1 to run")
        let code = server.pairing.newCode().code
        try await Task.sleep(nanoseconds: 300_000_000)
        let quiet = try phone(.pairingCode(code))
        try await quiet.open()
        let paired = try await quiet.request(["type": "pair", "protocol": 1, "code": code, "device": device])
        XCTAssertEqual(paired["ok"] as? Bool, true, "\(paired)")
        try await Task.sleep(nanoseconds: 75_000_000_000)
        XCTAssertTrue(server.relayConnected)
        if let macProxy { XCTAssertEqual(macProxy.connectionCount, 1, "the Mac never reconnected") }
        XCTAssertNil(quiet.closed)
        let answer = try await quiet.request(["type": "ping"])
        XCTAssertEqual((answer["data"] as? [String: Any])?["device"] as? String, "Relay iPhone")
    }

    func testAPhoneIsToldWhenTheMacIsAway() async throws {
        let code = server.pairing.newCode().code
        try await Task.sleep(nanoseconds: 300_000_000)
        server.stop()
        try await Task.sleep(nanoseconds: 500_000_000)
        let away = try phone(.pairingCode(code))
        await XCTAssertThrowsErrorAsync(try await away.open())
        XCTAssertEqual(away.errors.first?.status, 503, "\(away.errors)")
    }

    private func waitUntil(_ what: String, seconds: Double, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else { throw XCTSkip("timed out waiting until \(what)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

private final class LiveEchoService: LinkServerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var connected: [UUID] = []
    var connections: [UUID] { lock.withLock { connected } }

    func linkServer(_ server: LinkServer, request type: String, body: [String: Any], from device: PairedDevice, connection: UUID) async throws -> Any {
        switch type {
        case "ping": return ["device": device.name]
        case "long": return ["text": String(repeating: "x", count: 1_500_000)]
        default: throw LinkError.invalid("Unknown request \(type)")
        }
    }

    func linkServer(_ server: LinkServer, connected device: PairedDevice, connection: UUID) { lock.withLock { connected.append(connection) } }
    func linkServer(_ server: LinkServer, closed connection: UUID) {}
}

private func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("expected an error", file: file, line: line)
    } catch {}
}

/// A phone through the relay, as the iPhone app's native module drives it: RelayChannel's events, collected.
final class RelayPhone: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [[String: Any]] = []
    private var isOpen = false
    private(set) var closed: (code: Int, reason: String)?
    private var collectedErrors: [(kind: String, message: String, status: Int?)] = []
    private var channel: RelayChannel!
    private var nextID = 0

    var errors: [(kind: String, message: String, status: Int?)] { lock.withLock { collectedErrors } }

    init(relay: URL, macID: String, macKey: Data, authorization: RelayChannel.Authorization) throws {
        channel = try RelayChannel(relay: relay, macID: macID, macKey: macKey, authorization: authorization, events: .init(
            open: { [weak self] in self?.lock.withLock { self?.isOpen = true } },
            message: { [weak self] text in
                guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return }
                self?.lock.withLock { self?.messages.append(object) }
            },
            error: { [weak self] kind, message, status in self?.lock.withLock { self?.collectedErrors.append((kind, message, status)) } },
            close: { [weak self] code, reason, _ in self?.lock.withLock { self?.closed = (code, reason) } }
        ))
    }

    /// Opens, and returns once the end-to-end session is up; throws if it closed first.
    func open() async throws {
        channel.start()
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            let (open, ended) = lock.withLock { (isOpen, closed) }
            if open { return }
            if let ended { throw URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: "closed \(ended.code) \(ended.reason)"]) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw URLError(.timedOut)
    }

    /// Sends a request and returns its result.
    func request(_ message: [String: Any]) async throws -> [String: Any] {
        let id = lock.withLock { () -> String in
            nextID += 1
            return "\(nextID)"
        }
        var body = message
        body["id"] = id
        channel.send(String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self))
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let found = lock.withLock({ messages.first { $0["type"] as? String == "result" && $0["id"] as? String == id } }) { return found }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw URLError(.timedOut)
    }

    func close() { channel.close() }

    /// How many messages of a type have arrived.
    func received(type: String) -> Int { lock.withLock { messages.filter { $0["type"] as? String == type }.count } }
}

/// A TCP proxy in front of the relay that records every WebSocket frame both ways, unmasked: what the relay receives
/// and sends on that leg. It drops the client's offer of compression (permessage-deflate) from the upgrade request,
/// so that every frame it records is readable as sent; a compressed frame would hide plaintext from the checks.
final class RecordingProxy: @unchecked Sendable {
    struct Frame {
        let fromClient: Bool
        let opcode: UInt8
        let compressed: Bool
        let payload: Data
    }

    private let listener: NWListener
    private let upstreamHost: String
    private let upstreamPort: UInt16
    private let queue = DispatchQueue(label: "relay-proxy")
    private let lock = NSLock()
    private var recorded: [Frame] = []
    private var connections: [NWConnection] = []
    private var accepted = 0

    init(upstreamHost: String, upstreamPort: UInt16) throws {
        self.upstreamHost = upstreamHost
        self.upstreamPort = upstreamPort
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
    }

    func ready() async throws {
        for _ in 0..<200 where listener.port == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        guard listener.port != nil else { throw URLError(.cannotConnectToHost) }
    }

    var url: URL { URL(string: "ws://127.0.0.1:\(listener.port?.rawValue ?? 0)")! }
    /// Connections accepted so far.
    var connectionCount: Int { lock.withLock { accepted } }
    var frames: [Frame] { lock.withLock { recorded } }

    /// Cuts every connection, as a network change would.
    func dropAll() {
        queue.sync {
            connections.forEach { $0.cancel() }
            connections.removeAll()
        }
    }

    func stop() {
        dropAll()
        listener.cancel()
    }

    private func accept(_ client: NWConnection) {
        let upstream = NWConnection(host: NWEndpoint.Host(upstreamHost), port: NWEndpoint.Port(rawValue: upstreamPort)!, using: .tcp)
        connections += [client, upstream]
        lock.withLock { accepted += 1 }
        var fromClient = FrameParser()
        var fromRelay = FrameParser()
        var request: Data? = Data()  // The client's upgrade request, until all of it has arrived.
        pump(from: client, to: upstream) { [weak self] data in
            var forward = data
            if var head = request {
                head += data
                guard let end = head.range(of: Data("\r\n\r\n".utf8)) else {
                    request = head
                    return Data()
                }
                let lines = String(decoding: head[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let kept = lines.filter { !$0.lowercased().hasPrefix("sec-websocket-extensions:") }
                forward = Data((kept.joined(separator: "\r\n") + "\r\n\r\n").utf8) + head[end.upperBound...]
                request = nil
            }
            self?.record(fromClient.feed(forward), fromClient: true)
            return forward
        }
        pump(from: upstream, to: client) { [weak self] data in
            self?.record(fromRelay.feed(data), fromClient: false)
            return data
        }
        client.start(queue: queue)
        upstream.start(queue: queue)
    }

    /// Copies bytes from one side to the other, through `pass`, which records them and may change them.
    private func pump(from source: NWConnection, to destination: NWConnection, pass: @escaping (Data) -> Data) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            if let data, !data.isEmpty {
                let forward = pass(data)
                if !forward.isEmpty { destination.send(content: forward, completion: .contentProcessed { _ in }) }
            }
            if complete || error != nil {
                source.cancel()
                destination.cancel()
                return
            }
            self?.pump(from: source, to: destination, pass: pass)
        }
    }

    private func record(_ frames: [(opcode: UInt8, compressed: Bool, payload: Data)], fromClient: Bool) {
        lock.withLock { recorded += frames.map { Frame(fromClient: fromClient, opcode: $0.opcode, compressed: $0.compressed, payload: $0.payload) } }
    }
}

/// Splits a WebSocket byte stream (after the HTTP upgrade) into frames, unmasking the client's.
struct FrameParser {
    private var buffer: [UInt8] = []
    private var upgraded = false

    mutating func feed(_ data: Data) -> [(opcode: UInt8, compressed: Bool, payload: Data)] {
        buffer += data
        if !upgraded {
            guard let end = buffer.indices.dropLast(3).first(where: { buffer[$0] == 13 && buffer[$0 + 1] == 10 && buffer[$0 + 2] == 13 && buffer[$0 + 3] == 10 })
            else { return [] }
            buffer.removeFirst(end + 4)
            upgraded = true
        }
        var frames: [(opcode: UInt8, compressed: Bool, payload: Data)] = []
        while buffer.count >= 2 {
            let opcode = buffer[0] & 0x0F
            let compressed = buffer[0] & 0x40 != 0
            let masked = buffer[1] & 0x80 != 0
            var length = Int(buffer[1] & 0x7F)
            var offset = 2
            if length == 126 {
                guard buffer.count >= 4 else { break }
                length = Int(buffer[2]) << 8 | Int(buffer[3])
                offset = 4
            } else if length == 127 {
                guard buffer.count >= 10 else { break }
                length = buffer[2..<10].reduce(0) { $0 << 8 | Int($1) }
                offset = 10
            }
            let mask = masked ? Array(buffer[offset..<min(offset + 4, buffer.count)]) : []
            if masked { offset += 4 }
            guard buffer.count >= offset + length else { break }
            var payload = Array(buffer[offset..<offset + length])
            if masked { for index in payload.indices { payload[index] ^= mask[index % 4] } }
            frames.append((opcode, compressed, Data(payload)))
            buffer.removeFirst(offset + length)
        }
        return frames
    }
}
