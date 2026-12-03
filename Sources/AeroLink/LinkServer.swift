import Foundation
import HostKit
import Network
import Security

/// What the server asks of the rest of Aero Link.
public protocol LinkServerDelegate: AnyObject, Sendable {
    /// One request from an authenticated phone. Returns the result's `data` (a JSON object), or throws `LinkError`.
    func linkServer(_ server: LinkServer, request type: String, body: [String: Any], from device: PairedDevice, connection: UUID) async throws -> Any
    /// A phone finished `pair` or `hello`.
    func linkServer(_ server: LinkServer, connected device: PairedDevice, connection: UUID)
    /// A phone's connection ended.
    func linkServer(_ server: LinkServer, closed connection: UUID)
}

/// One connection, from accept to close: direct, or through the relay. Touched only on the server's queue.
final class LinkConnection {
    let id = UUID()
    let channel: LinkChannel
    let address: String
    var device: PairedDevice?
    /// When it paired or said hello: of a phone's connections, the newest is the one to ask things of.
    var authenticatedAt: Date?
    var watchingLive = false
    var frameInFlight = false
    var closing = false

    init(channel: LinkChannel, address: String) {
        self.channel = channel
        self.address = address
    }
}

/// Aero Link's listener: WebSocket over TLS with the Mac's pinned identity, on every interface; and, when a relay is
/// configured, the phones that reach this Mac through it (end-to-end encrypted, docs/aero-relay.md). A connection must
/// pair or say hello with a device token first, within 10 seconds; until then nothing else is answered.
public final class LinkServer: @unchecked Sendable {
    public static let basePort: UInt16 = 47800
    static let portCount: UInt16 = 10
    static let authDeadline: TimeInterval = 10
    public static let protocolVersion = 1

    public let identity: LinkIdentity
    public let pairing: PairingStore
    public let macID: String
    public let macName: String
    public weak var delegate: LinkServerDelegate?

    private let queue = DispatchQueue(label: "com.aero.link.server")
    private var listener: NWListener?
    private var connections: [UUID: LinkConnection] = [:]
    private var listeningPort: UInt16?
    private var stopped = false
    private var relay: RelayClient?
    private let relayLock = NSLock()
    private var configuredRelay: RelaySettings?
    private let revocations: RelayRevocations

    public init(identity: LinkIdentity, pairing: PairingStore, macID: String, macName: String) {
        self.identity = identity
        self.pairing = pairing
        self.macID = macID
        self.macName = macName
        revocations = RelayRevocations(directory: pairing.directory)
        pairing.onChange = { [weak self] change in self?.queue.async { self?.pairingChanged(change) } }
    }

    /// The relay this Mac uses, if any. Set it before `start()` to choose one (tests do); otherwise `start()` uses the
    /// configured relay (`RelaySettings.configuredURL()`) with this Mac's keys from the keychain.
    public var relaySettings: RelaySettings? {
        get { relayLock.withLock { configuredRelay } }
        set { relayLock.withLock { configuredRelay = newValue } }
    }

    /// The pairing link's relay parameters: `k`, this Mac's end-to-end key, and `r`, the relay. None without a relay.
    public var relayPairingItems: [URLQueryItem] {
        guard let settings = relaySettings else { return [] }
        return [URLQueryItem(name: "k", value: settings.keys.agreementPublicKey), URLQueryItem(name: "r", value: settings.url.absoluteString)]
    }

    /// Whether this Mac is connected to its relay now.
    public var relayConnected: Bool { queue.sync { relay?.state == .ready } }

    /// The port it listens on, once listening.
    public var port: UInt16? { queue.sync { listeningPort } }

    public func start() {
        queue.async {
            self.stopped = false
            self.listen(on: Self.basePort)
        }
        startRelay()
    }

    public func stop() {
        queue.sync {
            stopped = true
            listener?.cancel()
            listener = nil
            listeningPort = nil
            relay?.stop()
            relay = nil
            let all = connections.values
            connections.removeAll()
            all.forEach { $0.channel.cancel() }
        }
    }

    // MARK: Listening

    private func listen(on port: UInt16) {
        guard !stopped else { return }
        let tls = NWProtocolTLS.Options()
        guard let secIdentity = sec_identity_create(identity.identity) else { return }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let parameters = NWParameters(tls: tls)
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        websocket.maximumMessageSize = 1 << 20
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        parameters.allowLocalEndpointReuse = true
        guard let endpointPort = NWEndpoint.Port(rawValue: port), let listener = try? NWListener(using: parameters, on: endpointPort) else {
            retryLater()
            return
        }
        listener.service = NWListener.Service(name: macName, type: "_aero-link._tcp", domain: nil,
                                              txtRecord: NWTXTRecord(["id": macID, "v": "\(Self.protocolVersion)"]))
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.listeningPort = port
            case .failed(let error):
                listener?.cancel()
                if self.listener === listener { self.listener = nil; self.listeningPort = nil }
                if case .posix(let code) = error, code == .EADDRINUSE, port + 1 < Self.basePort + Self.portCount {
                    self.listen(on: port + 1)
                } else {
                    self.retryLater()
                }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        self.listener = listener
        listener.start(queue: queue)
    }

    private func retryLater() {
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.listener == nil, !self.stopped else { return }
            self.listen(on: Self.basePort)
        }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        adopt(DirectChannel(connection: connection, queue: queue), address: Self.address(of: connection.endpoint))
    }

    /// A phone's connection, direct or through the relay: from here on both are handled the same way.
    private func adopt(_ channel: LinkChannel, address: String) {
        let link = LinkConnection(channel: channel, address: address)
        connections[link.id] = link
        channel.start(onMessage: { [weak self] data in
            guard let self, self.connections[link.id] != nil, !link.closing else { return }
            self.handle(data, from: link)
        }, onClose: { [weak self] in
            self?.forget(link)
        })
        queue.asyncAfter(deadline: .now() + Self.authDeadline) { [weak self] in
            guard let self, link.device == nil, self.connections[link.id] != nil else { return }
            self.close(link)
        }
    }

    private func forget(_ link: LinkConnection) {
        guard connections.removeValue(forKey: link.id) != nil else { return }
        let id = link.id
        if link.device != nil { delegate?.linkServer(self, closed: id) }
    }

    private func close(_ link: LinkConnection) {
        link.closing = true
        link.channel.cancel()
        forget(link)
    }

    // MARK: Messages

    private func handle(_ data: Data, from link: LinkConnection) {
        guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let type = message["type"] as? String else {
            if link.device == nil { close(link) } else { reply(link, id: nil, error: LinkError.invalid("The message is not a JSON object with a type")) }
            return
        }
        let requestID = (message["id"] as? String) ?? (message["id"] as? NSNumber)?.stringValue
        guard let device = link.device else {
            authenticate(link, type: type, id: requestID, message: message)
            return
        }
        // A phone revoked on the Mac is dropped at its next message.
        guard pairing.isPaired(device.id) else {
            reply(link, id: requestID, error: LinkError.unauthorized, thenClose: true)
            return
        }
        let linkID = link.id
        Task { [weak self] in
            guard let self, let delegate = self.delegate else { return }
            do {
                let data = try await delegate.linkServer(self, request: type, body: message, from: device, connection: linkID)
                self.queue.async { self.reply(link, id: requestID, data: data) }
            } catch let error as LinkError {
                self.queue.async { self.reply(link, id: requestID, error: error) }
            } catch {
                self.queue.async { self.reply(link, id: requestID, error: LinkError("internal", "\(error)")) }
            }
        }
    }

    private func authenticate(_ link: LinkConnection, type: String, id: String?, message: [String: Any]) {
        do {
            guard type == "pair" || type == "hello" else { throw LinkError.unauthorized }
            let version = (message["protocol"] as? NSNumber)?.intValue ?? Self.protocolVersion
            guard version == Self.protocolVersion else {
                throw LinkError.invalid("This version of the Aero app speaks protocol \(version); the Mac speaks \(Self.protocolVersion). Update both.")
            }
            var data: [String: Any] = ["mac": ["id": macID, "name": macName], "protocol": Self.protocolVersion]
            let device: PairedDevice
            if type == "pair" {
                let paired = try pairing.pair(code: message["code"] as? String ?? "", device: message["device"] as? [String: Any] ?? [:],
                                              address: link.address)
                device = paired.0
                data["device_token"] = paired.token
            } else {
                device = try pairing.authenticate(deviceID: message["device_id"] as? String ?? "", token: message["token"] as? String ?? "",
                                                  address: link.address)
            }
            link.device = device
            link.authenticatedAt = Date()
            if let relay = relayCredential(for: device.id) { data["relay"] = relay }
            reply(link, id: id, data: data)
            delegate?.linkServer(self, connected: device, connection: link.id)
        } catch let error as LinkError {
            reply(link, id: id, error: error, thenClose: true)
        } catch {
            reply(link, id: id, error: LinkError("internal", "\(error)"), thenClose: true)
        }
    }

    private func reply(_ link: LinkConnection, id: String?, data: Any) {
        var message: [String: Any] = ["type": "result", "ok": true, "data": data]
        if let id { message["id"] = id }
        send(message, to: link)
    }

    private func reply(_ link: LinkConnection, id: String?, error: LinkError, thenClose: Bool = false) {
        var message: [String: Any] = ["type": "result", "ok": false, "error": ["code": error.code, "message": error.message]]
        if let id { message["id"] = id }
        send(message, to: link) { [weak self] in
            if thenClose { self?.queue.async { self?.close(link) } }
        }
    }

    private func send(_ message: [String: Any], to link: LinkConnection, acknowledged: Bool = false, completion: (() -> Void)? = nil) {
        guard !link.closing, let data = LinkWire.data(message) else {
            completion?()
            return
        }
        link.channel.send(data, acknowledged: acknowledged) { completion?() }
    }

    // MARK: For the coordinator

    /// Sends to every authenticated phone.
    public func broadcast(_ message: [String: Any]) {
        queue.async {
            for link in self.connections.values where link.device != nil { self.send(message, to: link) }
        }
    }

    /// Sends a frame to the phones watching that are not still receiving the previous one: a slow phone skips frames
    /// instead of falling behind.
    public func sendFrame(_ message: [String: Any]) {
        queue.async {
            for link in self.connections.values where link.device != nil && link.watchingLive && !link.frameInFlight {
                link.frameInFlight = true
                self.send(message, to: link, acknowledged: true) { [weak self] in self?.queue.async { link.frameInFlight = false } }
            }
        }
    }

    /// Sends to one connection.
    public func send(_ message: [String: Any], toConnection id: UUID) {
        queue.async {
            guard let link = self.connections[id], link.device != nil else { return }
            self.send(message, to: link)
        }
    }

    public func setWatching(_ connection: UUID, _ watching: Bool) {
        queue.async { self.connections[connection]?.watchingLive = watching }
    }

    /// Whether any phone is watching the live view.
    public var hasWatchers: Bool {
        queue.sync { connections.values.contains { $0.device != nil && $0.watchingLive } }
    }

    /// Ends the connections of a device that was revoked.
    public func disconnect(deviceID: String) {
        queue.async {
            for link in self.connections.values where link.device?.id == deviceID { self.close(link) }
        }
    }

    /// Ids of the phones connected now.
    public var connectedDeviceIDs: Set<String> {
        queue.sync { Set(connections.values.compactMap { $0.device?.id }) }
    }

    /// Sends to one phone, on its newest connection (a phone may have an old one still closing). False when it has none.
    @discardableResult
    public func send(_ message: [String: Any], toDevice deviceID: String) -> Bool {
        queue.sync {
            let newest = connections.values.filter { $0.device?.id == deviceID && !$0.closing }
                .max { ($0.authenticatedAt ?? .distantPast) < ($1.authenticatedAt ?? .distantPast) }
            guard let newest else { return false }
            send(message, to: newest)
            return true
        }
    }

    // MARK: The relay

    private func startRelay() {
        if let settings = relaySettings {
            queue.async { self.runRelay(settings) }
            return
        }
        guard let url = RelaySettings.configuredURL() else { return }
        // The keychain may be slow (or ask the user) the first time: read it off the server's queue.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                let settings = RelaySettings(url: url, keys: try RelayKeys.loadOrCreate())
                guard let self else { return }
                self.relaySettings = settings
                self.queue.async { self.runRelay(settings) }
            } catch {
                HostLog.logger("relay").error("no relay: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func runRelay(_ settings: RelaySettings) {
        guard !stopped, relay == nil else { return }
        let client = RelayClient(settings: settings, macID: macID, queue: queue, revocations: revocations)
        client.adopt = { [weak self] session in self?.adopt(session, address: session.address) }
        relay = client
        client.setPairingCode(pairing.openCode)
        client.start()
    }

    /// Keeps the relay in step with pairing: the open code (as a ticket), and revoked devices.
    private func pairingChanged(_ change: PairingStore.Change) {
        switch change {
        case .codeIssued(let code, let expires):
            relay?.setPairingCode((code, expires))
        case .codeUsed:
            relay?.setPairingCode(nil)
        case .revoked(let deviceID):
            guard relaySettings != nil else { return }
            // Credentials issued up to now stop working at the relay. Sent a second later, so a phone that unpaired
            // itself gets its answer before the relay closes it.
            revocations.add(deviceID, before: LinkClock.nowMs())
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.relay?.syncRevocations() }
        }
    }

    /// What a phone needs to reach this Mac through the relay, sent with `pair` and `hello` results: the relay, this
    /// Mac's end-to-end key, and a fresh credential for the relay, signed by this Mac.
    private func relayCredential(for deviceID: String) -> [String: Any]? {
        guard let settings = relaySettings,
              let credential = try? settings.keys.credential(macID: macID, deviceID: deviceID, issuedAt: LinkClock.nowMs()) else { return nil }
        return ["url": settings.url.absoluteString, "key": settings.keys.agreementPublicKey, "credential": credential]
    }

    static func address(of endpoint: NWEndpoint) -> String {
        if case .hostPort(let host, _) = endpoint {
            switch host {
            case .ipv4(let address): return "\(address)"
            case .ipv6(let address): return "\(address)"
            case .name(let name, _): return name
            @unknown default: return "\(host)"
            }
        }
        return "\(endpoint)"
    }
}
