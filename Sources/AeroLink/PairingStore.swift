import Foundation

/// A phone paired with this Mac. Only a hash of its token is kept.
public struct PairedDevice: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var model: String
    public var os: String
    public var appVersion: String
    var tokenHash: String
    public var pairedAt: Int64
    public var lastSeenAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, name, model, os
        case appVersion = "app_version", tokenHash = "token_hash", pairedAt = "paired_at", lastSeenAt = "last_seen_at"
    }
}

/// The phones paired with this Mac, the one pairing code that may be open, and the limit on failed attempts.
public final class PairingStore: @unchecked Sendable {
    /// How long a pairing code works.
    public static let codeLifetime: TimeInterval = 5 * 60
    /// Failed attempts from one address allowed per minute.
    static let failureLimit = 5

    /// Where the store keeps its files; the relay's pending revocations live here too.
    let directory: URL
    private let url: URL
    private let lock = NSLock()
    private var devicesByID: [String: PairedDevice]
    private var code: (value: String, expires: Date)?
    private var failures: [String: [Date]] = [:]
    private let now: () -> Date

    public init(directory: URL, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        url = directory.appendingPathComponent("devices.json")
        self.now = now
        let saved = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([PairedDevice].self, from: $0) } ?? []
        devicesByID = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    public var devices: [PairedDevice] {
        lock.withLock { devicesByID.values.sorted { $0.pairedAt < $1.pairedAt } }
    }

    /// A new pairing code, replacing any open one. It works once, for `codeLifetime`.
    public func newCode() -> (code: String, expires: Date) {
        let made = lock.withLock { () -> (code: String, expires: Date) in
            let made = (value: Base64URL.random(bytes: 16), expires: now().addingTimeInterval(Self.codeLifetime))
            code = made
            return (made.value, made.expires)
        }
        tell(.codeIssued(code: made.code, expires: made.expires))
        return made
    }

    /// The open code, while it works.
    public var openCode: (code: String, expires: Date)? {
        lock.withLock { () -> (code: String, expires: Date)? in
            guard let code, code.expires > now() else { return nil }
            return (code.value, code.expires)
        }
    }

    /// Pairs a phone that presented the open code: the code is used up, and the phone's token is returned. A phone
    /// that pairs again (same device id) gets a new token; its old one stops working.
    public func pair(code presented: String, device: [String: Any], address: String) throws -> (PairedDevice, token: String) {
        let paired = try lock.withLock { () -> (PairedDevice, token: String) in
            try checkNotBlocked(address)
            guard let open = code, open.expires > now() else {
                recordFailure(address)
                throw LinkError("pairing_expired", "This pairing code has expired. Show a new one in Aero on the Mac.")
            }
            guard constantTimeEqual(open.value, presented) else {
                recordFailure(address)
                throw LinkError("pairing_expired", "This pairing code is not the one Aero is showing. Scan it again.")
            }
            guard let id = device["id"] as? String, !id.isEmpty, id.count <= 100 else { throw LinkError.invalid("The device has no id") }
            code = nil
            return issue(id: id, device: device)
        }
        tell(.codeUsed)
        return paired
    }

    /// A token for a phone that is already trusted another way, with no pairing code: an iPhone on the person's own
    /// Apple ID, asking through iCloud (`device.link`). Like pairing again, it replaces the phone's earlier token.
    public func link(deviceID id: String, device: [String: Any]) throws -> (PairedDevice, token: String) {
        guard !id.isEmpty, id.count <= 100 else { throw LinkError.invalid("The device has no id") }
        return lock.withLock { issue(id: id, device: device) }
    }

    /// Records the phone with a new token and returns both. Called with the lock held.
    private func issue(id: String, device: [String: Any]) -> (PairedDevice, token: String) {
        let token = Base64URL.random(bytes: 32)
        let stamp = Int64(now().timeIntervalSince1970 * 1000)
        let paired = PairedDevice(
            id: id, name: Self.field(device["name"], "iPhone"), model: Self.field(device["model"], ""), os: Self.field(device["os"], ""),
            appVersion: Self.field(device["app_version"], ""), tokenHash: sha256Hex(token), pairedAt: stamp, lastSeenAt: stamp
        )
        devicesByID[id] = paired
        save()
        return (paired, token)
    }

    /// The paired device this token belongs to, or nil (counted as a failure for the address).
    public func authenticate(deviceID: String, token: String, address: String) throws -> PairedDevice {
        try lock.withLock {
            try checkNotBlocked(address)
            guard var device = devicesByID[deviceID], constantTimeEqual(device.tokenHash, sha256Hex(token)) else {
                recordFailure(address)
                throw LinkError.unauthorized
            }
            device.lastSeenAt = Int64(now().timeIntervalSince1970 * 1000)
            devicesByID[deviceID] = device
            save()
            return device
        }
    }

    public func isPaired(_ deviceID: String) -> Bool { lock.withLock { devicesByID[deviceID] != nil } }

    public func revoke(_ deviceID: String) {
        lock.withLock {
            devicesByID[deviceID] = nil
            save()
        }
        tell(.revoked(deviceID: deviceID))
    }

    // MARK: Changes

    /// What the link server keeps the relay in step with.
    enum Change {
        case codeIssued(code: String, expires: Date)
        case codeUsed
        case revoked(deviceID: String)
    }

    private var observer: (@Sendable (Change) -> Void)?

    /// Told of each change, after the store's lock is released.
    var onChange: (@Sendable (Change) -> Void)? {
        get { lock.withLock { observer } }
        set { lock.withLock { observer = newValue } }
    }

    private func tell(_ change: Change) {
        onChange?(change)
    }

    private func checkNotBlocked(_ address: String) throws {
        let recent = (failures[address] ?? []).filter { now().timeIntervalSince($0) < 60 }
        failures[address] = recent
        if recent.count >= Self.failureLimit {
            throw LinkError("unauthorized", "Too many attempts. Wait a minute, then try again.")
        }
    }

    private func recordFailure(_ address: String) {
        failures[address, default: []].append(now())
    }

    private func save() {
        try? writePrivately(devicesByID.values.sorted { $0.pairedAt < $1.pairedAt }, to: url)
    }

    private static func field(_ value: Any?, _ fallback: String) -> String {
        guard let text = value as? String, !text.isEmpty else { return fallback }
        return String(text.prefix(80))
    }
}
