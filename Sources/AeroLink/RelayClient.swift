import AppKit
import CryptoKit
import Foundation
import HostKit
import Network

/// The envelope on the Mac's connection to the relay: a kind byte, the phone connection's id (4 bytes, big-endian),
/// then the body. docs/aero-relay.md has the details.
enum RelayEnvelope {
    /// Relay → Mac: a phone connected. Body: JSON `{"device_id": String?, "via": "device" | "pairing"}`.
    static let open: UInt8 = 0x01
    /// Either way: one phone's bytes.
    static let data: UInt8 = 0x02
    /// Either way: a phone's connection ended, or should. Body: the close code (2 bytes, big-endian), then a reason.
    static let close: UInt8 = 0x03

    static func encode(_ kind: UInt8, _ conn: UInt32, _ body: Data = Data()) -> Data {
        var out = Data([kind])
        withUnsafeBytes(of: conn.bigEndian) { out.append(contentsOf: $0) }
        out.append(body)
        return out
    }

    static func decode(_ data: Data) -> (kind: UInt8, conn: UInt32, body: Data)? {
        let bytes = Data(data)
        guard bytes.count >= 5 else { return nil }
        let conn = bytes[1..<5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return (bytes[0], conn, Data(bytes.dropFirst(5)))
    }

    static func closeBody(code: UInt16, reason: String) -> Data {
        var out = Data([UInt8(code >> 8), UInt8(code & 0xFF)])
        var text = reason
        while text.utf8.count > 123 { text.removeLast() }
        out.append(Data(text.utf8))
        return out
    }

    static func parseClose(_ body: Data) -> (code: UInt16, reason: String) {
        let bytes = Data(body)
        guard bytes.count >= 2 else { return (1000, "") }
        return (UInt16(bytes[0]) << 8 | UInt16(bytes[1]), String(decoding: bytes.dropFirst(2), as: UTF8.self))
    }
}

/// Revocations the relay has not confirmed yet, kept in a file so they reach it after a restart or while it was away.
final class RelayRevocations: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var pending: [String: Int64]

    init(directory: URL) {
        url = directory.appendingPathComponent("relay-revocations.json")
        pending = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Int64].self, from: $0) } ?? [:]
    }

    var all: [String: Int64] { lock.withLock { pending } }

    func add(_ deviceID: String, before: Int64) {
        lock.withLock {
            pending[deviceID] = max(pending[deviceID] ?? before, before)
            try? writePrivately(pending, to: url)
        }
    }

    func confirmed(_ deviceID: String, before: Int64) {
        lock.withLock {
            guard let wanted = pending[deviceID], wanted <= before else { return }
            pending[deviceID] = nil
            try? writePrivately(pending, to: url)
        }
    }
}

/// The Mac's connection to the relay: it connects out, proves it is this Mac, and keeps the connection up (reconnecting
/// with backoff, at once after waking or when the network changes). Each phone that reaches this Mac through the relay
/// becomes a `RelaySession`, handed to the link server once its end-to-end handshake is done. Used on the link
/// server's queue only; URLSession calls back on that queue too.
final class RelayClient: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    enum State: Equatable {
        case stopped, connecting, ready, waiting
    }

    static let pingInterval: TimeInterval = 25
    /// Nothing heard (not even a pong) for this long: the connection is dead.
    static let silenceLimit: TimeInterval = 60
    static let signInTimeout: TimeInterval = 15
    static let handshakeTimeout: TimeInterval = 10
    static let maxBackoff: TimeInterval = 60
    /// The longest message a phone may send the Mac, as on the local network.
    static let maxIncomingMessage = 1 << 20

    let settings: RelaySettings
    let macID: String
    let queue: DispatchQueue
    private let revocations: RelayRevocations
    /// Receives each phone's session once its handshake is done.
    var adopt: ((RelaySession) -> Void)?
    private let log = HostLog.logger("relay")

    private var urlSession: URLSession?
    private var task: URLSessionWebSocketTask?
    private(set) var state: State = .stopped
    private var failures = 0
    private var readyAt: Date?
    private var lastHeard = Date()
    private var sessions: [UInt32: RelaySession] = [:]
    private var keepalive: DispatchSourceTimer?
    private var retry: DispatchWorkItem?
    private var pathMonitor: NWPathMonitor?
    private var wakeObserver: NSObjectProtocol?
    private var maxFrame = 1 << 20
    private var ticket: (code: String, expires: Date)?
    /// Why the relay last refused this Mac, if it did.
    private(set) var refusal: String?

    init(settings: RelaySettings, macID: String, queue: DispatchQueue, revocations: RelayRevocations) {
        self.settings = settings
        self.macID = macID
        self.queue = queue
        self.revocations = revocations
        super.init()
    }

    /// Plaintext bytes per frame to a phone, so a frame and its envelope fit the relay's limit.
    var fragmentSize: Int { min(RelayE2E.maxFragment, maxFrame - 5 - 1 - 16) }

    // MARK: Running

    func start() {
        guard state == .stopped else { return }
        state = .waiting
        let operations = OperationQueue()
        operations.underlyingQueue = queue
        operations.maxConcurrentOperationCount = 1
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = Self.signInTimeout
        urlSession = URLSession(configuration: configuration, delegate: self, delegateQueue: operations)

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            self?.networkChanged()
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) {
            [weak self] _ in self?.queue.async { self?.networkChanged() }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.pingInterval, repeating: Self.pingInterval)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        keepalive = timer
        connect()
    }

    func stop() {
        guard state != .stopped else { return }
        state = .stopped
        retry?.cancel()
        retry = nil
        keepalive?.cancel()
        keepalive = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        endSessions()
        urlSession?.invalidateAndCancel()
        urlSession = nil
    }

    /// The open pairing code, so a phone can pair through the relay; nil when none is open.
    func setPairingCode(_ code: (code: String, expires: Date)?) {
        ticket = code
        if state == .ready { sendTicket() }
    }

    /// Sends every revocation the relay has not confirmed.
    func syncRevocations() {
        guard state == .ready else { return }
        for (deviceID, before) in revocations.all {
            sendText(["type": "revoke", "device_id": deviceID, "before": before])
        }
    }

    private func connect() {
        guard state != .stopped, let urlSession, let url = RelayE2E.macURL(relay: settings.url, macID: macID) else { return }
        retry?.cancel()
        retry = nil
        task?.cancel(with: .goingAway, reason: nil)
        endSessions()
        state = .connecting
        readyAt = nil
        lastHeard = Date()
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.signInTimeout
        let task = urlSession.webSocketTask(with: request)
        task.maximumMessageSize = 2 << 20
        self.task = task
        task.resume()
        receive(on: task)
        queue.asyncAfter(deadline: .now() + Self.signInTimeout) { [weak self, weak task] in
            guard let self, let task, self.task === task, self.state == .connecting else { return }
            self.lost(task, "the relay did not answer in time")
        }
    }

    /// The connection ended or failed: try again after a backoff (1, 2, 4… seconds, at most a minute, with jitter).
    private func lost(_ task: URLSessionWebSocketTask, _ why: String) {
        guard self.task === task, state != .stopped else { return }
        task.cancel(with: .goingAway, reason: nil)
        self.task = nil
        endSessions()
        if let readyAt, Date().timeIntervalSince(readyAt) > 60 { failures = 0 }
        failures += 1
        let delay = min(Self.maxBackoff, pow(2, Double(min(failures - 1, 6)))) * Double.random(in: 0.5...1.0)
        log.info("relay connection ended (\(why, privacy: .public)); trying again in \(Int(delay)) s")
        state = .waiting
        let item = DispatchWorkItem { [weak self] in self?.connect() }
        retry = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// After waking or a network change: reconnect now if waiting; if connected, check the connection still works.
    private func networkChanged() {
        switch state {
        case .waiting:
            failures = 0
            connect()
        case .ready:
            sendPing()
            let task = self.task
            let asked = Date()
            queue.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, let task, self.task === task, self.lastHeard < asked else { return }
                self.lost(task, "no answer after the network changed")
            }
        case .connecting, .stopped:
            break
        }
    }

    private func tick() {
        guard state == .ready, let task else { return }
        if Date().timeIntervalSince(lastHeard) > Self.silenceLimit {
            lost(task, "the relay went silent")
            return
        }
        sendPing()
    }

    private func sendPing() {
        task?.send(.string("ping")) { _ in }
    }

    // MARK: Receiving

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self, weak task] result in
            guard let self, let task, self.task === task else { return }
            switch result {
            case .success(let message):
                self.lastHeard = Date()
                switch message {
                case .string(let text): self.handleText(text, on: task)
                case .data(let data): self.handleEnvelope(data)
                @unknown default: break
                }
                if self.task === task { self.receive(on: task) }
            case .failure(let error):
                self.lost(task, error.localizedDescription)
            }
        }
    }

    private func handleText(_ text: String, on task: URLSessionWebSocketTask) {
        if text == "pong" { return }
        guard let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "challenge":
            guard state == .connecting, let nonce = message["nonce"] as? String,
                  let signature = try? settings.keys.answer(challenge: nonce, macID: macID) else { return }
            sendText(["type": "auth", "key": settings.keys.signingPublicKey, "sig": signature, "client": "aero-mac/1"])
        case "ready":
            guard state == .connecting else { return }
            state = .ready
            readyAt = Date()
            refusal = nil
            if let limits = message["limits"] as? [String: Any], let frame = (limits["max_frame_bytes"] as? NSNumber)?.intValue, frame > 1024 {
                maxFrame = frame
            }
            log.info("relay connected\((message["registered"] as? Bool) == true ? " (registered this Mac)" : "", privacy: .public)")
            sendTicket()
            syncRevocations()
        case "revoked":
            if let deviceID = message["device_id"] as? String, let before = (message["before"] as? NSNumber)?.int64Value {
                revocations.confirmed(deviceID, before: before)
            }
        case "error":
            let code = message["code"] as? String ?? "error"
            log.error("relay refused: \(code, privacy: .public) \(message["message"] as? String ?? "", privacy: .public)")
            if code == "key_mismatch" || code == "bad_signature" || code == "not_allowed" {
                // Another key holds this Mac's id at the relay: retrying soon will not help.
                refusal = code
                failures = 10
            }
        default:
            break
        }
    }

    private func handleEnvelope(_ data: Data) {
        guard state == .ready, let envelope = RelayEnvelope.decode(data) else { return }
        switch envelope.kind {
        case RelayEnvelope.open:
            let info = (try? JSONSerialization.jsonObject(with: envelope.body)) as? [String: Any] ?? [:]
            sessions.removeValue(forKey: envelope.conn)?.closedByRelay()
            let session = RelaySession(conn: envelope.conn, deviceID: info["device_id"] as? String, via: info["via"] as? String ?? "device",
                                       client: self, staticKey: settings.keys.agreement, macID: macID)
            sessions[envelope.conn] = session
            queue.asyncAfter(deadline: .now() + Self.handshakeTimeout) { [weak session] in
                session?.handshakeDeadline()
            }
        case RelayEnvelope.data:
            sessions[envelope.conn]?.receive(envelope.body)
        case RelayEnvelope.close:
            sessions.removeValue(forKey: envelope.conn)?.closedByRelay()
        default:
            break
        }
    }

    // MARK: Sending

    private func sendText(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        task?.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    private func sendTicket() {
        if let ticket, ticket.expires > Date() {
            let ttl = Int64(ticket.expires.timeIntervalSinceNow * 1000)
            sendText(["type": "pairing", "ticket": RelayE2E.pairingTicket(code: ticket.code), "ttl_ms": ttl])
        } else {
            sendText(["type": "pairing", "ticket": NSNull()])
        }
    }

    /// Sends an envelope; `completion` runs once it has left (or failed to).
    func send(_ kind: UInt8, _ conn: UInt32, _ body: Data, completion: (() -> Void)? = nil) {
        guard state == .ready, let task else {
            completion?()
            return
        }
        task.send(.data(RelayEnvelope.encode(kind, conn, body))) { _ in completion?() }
    }

    func forget(_ conn: UInt32) {
        sessions[conn] = nil
    }

    private func endSessions() {
        let ended = sessions.values
        sessions.removeAll()
        ended.forEach { $0.closedByRelay() }
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
                    reason: Data?) {
        lost(webSocketTask, "closed (\(closeCode.rawValue)) \(reason.map { String(decoding: $0, as: UTF8.self) } ?? "")")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let webSocketTask = task as? URLSessionWebSocketTask else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        lost(webSocketTask, status.map { "HTTP \($0)" } ?? error?.localizedDescription ?? "ended")
    }
}

/// One phone's session through the relay: the end-to-end handshake, then its messages, encrypted. A `LinkChannel`, so the
/// link server treats it like a direct connection.
final class RelaySession: LinkChannel {
    let conn: UInt32
    let deviceID: String?
    let via: String
    private weak var client: RelayClient?
    private var responder: NoiseResponder?
    private var channel: RelayE2EChannel?
    private var onMessage: ((Data) -> Void)?
    private var onClose: (() -> Void)?
    private var ended = false
    private var awaitingAcks: [(id: Int, done: () -> Void)] = []
    private var nextAckID = 0
    /// An ack that does not come within this long releases the next frame anyway.
    static let ackTimeout: TimeInterval = 10

    init(conn: UInt32, deviceID: String?, via: String, client: RelayClient, staticKey: Curve25519.KeyAgreement.PrivateKey, macID: String) {
        self.conn = conn
        self.deviceID = deviceID
        self.via = via
        self.client = client
        responder = NoiseResponder(staticKey: staticKey, prologue: RelayE2E.prologue(macID: macID))
    }

    /// Where the phone comes from, as the link server records it (and counts failed attempts by).
    var address: String { "relay:\(deviceID ?? "pairing")" }

    var isOpen: Bool { channel != nil && !ended }

    /// A frame from the phone.
    func receive(_ frame: Data) {
        guard !ended else { return }
        do {
            if var responder {
                guard frame.first == RelayE2E.Kind.handshakeInitiation else { throw NoiseError.badMessage }
                _ = try responder.readMessage1(Data(frame.dropFirst()))
                let (reply, noise) = try responder.writeMessage2()
                self.responder = nil
                channel = RelayE2EChannel(noise, maxMessage: RelayClient.maxIncomingMessage)
                client?.send(RelayEnvelope.data, conn, Data([RelayE2E.Kind.handshakeResponse]) + reply)
                client?.adopt?(self)
                return
            }
            guard var channel else { throw NoiseError.badMessage }
            let incoming = try channel.open(frame)
            switch incoming {
            case .message(let message, let wantsAck):
                if wantsAck { client?.send(RelayEnvelope.data, conn, try channel.ack()) }
                self.channel = channel
                onMessage?(message)
            case .ack:
                self.channel = channel
                releaseOldestAck()
            case .partial:
                self.channel = channel
            }
        } catch {
            // A frame that does not decrypt: the wrong key, or bytes changed on the way. Nothing more from this phone is trusted.
            finish(sendClose: true, code: 4400, reason: "bad frame")
        }
    }

    func handshakeDeadline() {
        if !ended, channel == nil { finish(sendClose: true, code: 4408, reason: "handshake timed out") }
    }

    // MARK: LinkChannel

    func start(onMessage: @escaping (Data) -> Void, onClose: @escaping () -> Void) {
        self.onMessage = onMessage
        self.onClose = onClose
    }

    func send(_ message: Data, acknowledged: Bool, completion: @escaping () -> Void) {
        guard !ended, var channel, let client else {
            completion()
            return
        }
        let frames: [Data]
        do {
            frames = try channel.seal(message, wantsAck: acknowledged, fragment: client.fragmentSize)
        } catch {
            completion()
            return
        }
        self.channel = channel
        for (index, frame) in frames.enumerated() {
            let last = index == frames.count - 1
            client.send(RelayEnvelope.data, conn, frame, completion: last && !acknowledged ? completion : nil)
        }
        if acknowledged { awaitAck(completion) }
    }

    func cancel() {
        finish(sendClose: true, code: 1000, reason: "")
    }

    /// The relay ended it (the phone left, or the relay connection is gone).
    func closedByRelay() {
        finish(sendClose: false)
    }

    private func finish(sendClose: Bool, code: UInt16 = 1000, reason: String = "") {
        guard !ended else { return }
        ended = true
        if sendClose { client?.send(RelayEnvelope.close, conn, RelayEnvelope.closeBody(code: code, reason: reason)) }
        client?.forget(conn)
        let waiting = awaitingAcks
        awaitingAcks.removeAll()
        waiting.forEach { $0.done() }
        let onClose = self.onClose
        self.onClose = nil
        onMessage = nil
        onClose?()
    }

    private func awaitAck(_ done: @escaping () -> Void) {
        nextAckID += 1
        let id = nextAckID
        awaitingAcks.append((id, done))
        client?.queue.asyncAfter(deadline: .now() + Self.ackTimeout) { [weak self] in
            guard let self, let index = self.awaitingAcks.firstIndex(where: { $0.id == id }) else { return }
            self.awaitingAcks.remove(at: index).done()
        }
    }

    private func releaseOldestAck() {
        guard !awaitingAcks.isEmpty else { return }
        awaitingAcks.removeFirst().done()
    }
}
