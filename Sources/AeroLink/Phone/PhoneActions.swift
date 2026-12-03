import Foundation
import HostKit

/// How the Mac reaches phones on the local network (and through the relay): the link server.
public protocol PhoneLocalLink: AnyObject, Sendable {
    /// The phones connected now, by device id.
    var connectedDeviceIDs: Set<String> { get }
    /// Sends to one phone's newest connection; false when it has none.
    func send(_ message: [String: Any], toDevice deviceID: String) -> Bool
}

extension LinkServer: PhoneLocalLink {}

/// How the Mac reaches phones through iCloud: Aero Cloud keeps each action as an `Action` record until it is answered.
public protocol PhoneActionMailbox: AnyObject, Sendable {
    /// Saves the action for `phone` (its own device id). False when iPhones on the Apple ID aren't allowed.
    func post(_ action: JSONValue, id: String, phone: String) async -> Bool
    /// The action was answered, or is no longer wanted: its record goes.
    func remove(actionID: String) async
}

/// The Mac asking an iPhone to do what only it can (docs/aero-device.md): set a timer, read where it is, open a link.
/// The phone asked is the one the person texted from most recently that is reachable now: connected on the local
/// network (pushed an `action`), or seen through iCloud in the last two minutes (an `Action` record). Its
/// `action.result` comes back as a request, on either. No answer in 20 seconds is a `timeout`.
public actor PhoneActions {
    public enum Route: String, Sendable {
        case local, cloud
    }

    public static let defaultTimeout: TimeInterval = 20
    /// How recently a phone must have been heard through iCloud to be asked through it.
    public static let cloudReach: TimeInterval = 120
    /// The error codes a phone answers with; any other reads `failed`.
    static let codes: Set<String> = ["permission_denied", "unsupported", "unavailable", "invalid", "timeout", "failed"]

    struct Phone {
        var textedAt: Date?
        var heardAt: Date?
        var cloudSeenAt: Date?
    }

    struct Waiting {
        var phone: String
        var route: Route
        var continuation: CheckedContinuation<Result<JSONValue, HostError>, Never>
        var timer: Task<Void, Never>?
    }

    public nonisolated let timeout: TimeInterval
    private let now: @Sendable () -> Date
    private var phones: [String: Phone] = [:]
    private var local: PhoneLocalLink?
    private var cloud: PhoneActionMailbox?
    private var waiting: [String: Waiting] = [:]

    public init(timeout: TimeInterval = PhoneActions.defaultTimeout, now: @escaping @Sendable () -> Date = { Date() }) {
        self.timeout = timeout
        self.now = now
    }

    // MARK: How phones are reached

    public func attach(local: PhoneLocalLink?) {
        self.local = local
    }

    public func attach(cloud: PhoneActionMailbox) {
        self.cloud = cloud
    }

    /// Aero Cloud stopped: phones are no longer asked through iCloud.
    public func detach(cloud: PhoneActionMailbox) {
        if self.cloud === cloud { self.cloud = nil }
    }

    // MARK: What the link hears

    /// A request from a phone, as the link names it (`icloud:<id>` through iCloud). `texted`: it was a message.
    public func heard(from deviceID: String, texted: Bool = false) {
        let phone = Self.phoneID(deviceID)
        let at = now()
        phones[phone, default: Phone()].heardAt = at
        if texted { phones[phone, default: Phone()].textedAt = at }
        if LinkCoordinator.cloudPhoneID(deviceID) != nil { phones[phone, default: Phone()].cloudSeenAt = at }
    }

    /// A phone's `Device` record in iCloud says it was there at `at`.
    public func seen(throughCloud phoneID: String, at: Date) {
        let phone = Self.phoneID(phoneID)
        if (phones[phone]?.cloudSeenAt ?? .distantPast) < at { phones[phone, default: Phone()].cloudSeenAt = at }
    }

    /// The phone to ask now, and how; nil when none is reachable. Of the phones reachable, the one texted from most
    /// recently (then the one heard from most recently); on the local network when it is connected there.
    public func choice() -> (phone: String, route: Route)? {
        let current = now()
        var reachable: [String: Route] = [:]
        if cloud != nil {
            for (id, phone) in phones where current.timeIntervalSince(phone.cloudSeenAt ?? .distantPast) <= Self.cloudReach {
                reachable[id] = .cloud
            }
        }
        for id in local?.connectedDeviceIDs ?? [] { reachable[id] = .local }
        func rank(_ id: String) -> (Date, Date, String) {
            (phones[id]?.textedAt ?? .distantPast, phones[id]?.heardAt ?? .distantPast, id)
        }
        guard let best = reachable.keys.max(by: { rank($0) < rank($1) }), let route = reachable[best] else { return nil }
        return (best, route)
    }

    // MARK: Asking

    /// Asks the phone to do `name` with `args` and waits for its answer: the phone's `data`, or a `HostError` whose
    /// code is the phone's (`permission_denied`, `unsupported`, `invalid`, `failed`), or `unavailable` or `timeout`.
    public func perform(_ name: String, args: JSONValue) async throws -> JSONValue {
        guard let (phone, route) = choice() else { throw Self.unavailable }
        try Task.checkCancellation()
        let id = UUID().uuidString.lowercased()
        let message: JSONValue = ["type": "action", "id": .string(id), "name": .string(name), "args": args]
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting[id] = Waiting(phone: phone, route: route, continuation: continuation)
                deliver(id, message, to: phone, via: route)
            }
        } onCancel: {
            Task { await self.finish(id, .failure(HostError(.cancelled, "Stopped before their iPhone answered."))) }
        }
        return try outcome.get()
    }

    private func deliver(_ id: String, _ message: JSONValue, to phone: String, via route: Route) {
        let timeout = timeout
        waiting[id]?.timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.finish(id, .failure(Self.timedOut(timeout)))
        }
        switch route {
        case .local:
            let sent = (message.any as? [String: Any]).map { local?.send($0, toDevice: phone) ?? false } ?? false
            if !sent { finish(id, .failure(Self.unavailable)) }
        case .cloud:
            let cloud = cloud
            Task {
                let posted = await cloud?.post(message, id: id, phone: phone) ?? false
                if !posted { self.finish(id, .failure(Self.unavailable)) }
            }
        }
    }

    /// A phone's `action.result`, from `deviceID` as the link names it. False when no action of that phone's waits
    /// under its id (answered already, timed out, or never asked of it).
    public func answer(_ body: JSONValue, from deviceID: String) -> Bool {
        guard let id = body["id"]?.stringValue, let wait = waiting[id], wait.phone == Self.phoneID(deviceID) else { return false }
        if body["ok"]?.boolValue == true {
            let data = body["data"] ?? [:]
            finish(id, .success(data.objectValue != nil ? data : ["result": data]))
        } else {
            let error = body["error"]
            let given = error?["code"]?.stringValue ?? "failed"
            let code = Self.codes.contains(given) ? given : "failed"
            let message = error?["message"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "Their iPhone couldn't do it."
            finish(id, .failure(HostError(HostError.Code(rawValue: code), message)))
        }
        return true
    }

    /// Ends one wait. An action sent through iCloud goes once answered or given up on; one that timed out is left
    /// for its phone to find late, until Aero Cloud clears it after two minutes.
    private func finish(_ id: String, _ outcome: Result<JSONValue, HostError>) {
        guard let wait = waiting.removeValue(forKey: id) else { return }
        wait.timer?.cancel()
        wait.continuation.resume(returning: outcome)
        var timedOut = false
        if case .failure(let error) = outcome, error.code == .timeout { timedOut = true }
        if wait.route == .cloud, !timedOut, let cloud {
            Task { await cloud.remove(actionID: id) }
        }
    }

    /// How many actions wait for an answer now.
    public var waitingCount: Int { waiting.count }

    // MARK: Wording

    static func phoneID(_ deviceID: String) -> String {
        LinkCoordinator.cloudPhoneID(deviceID) ?? deviceID
    }

    static let unavailable = HostError(
        "unavailable",
        "Their iPhone isn't reachable right now; it may be locked with Aero closed. For a reminder that must ring, use reminders_create, which always works.")

    static func timedOut(_ seconds: TimeInterval) -> HostError {
        HostError(.timeout, """
            Their iPhone didn't answer within \(Int(seconds)) seconds; it may be locked with Aero closed. If it was to set or \
            cancel something, it may still happen when the phone catches up, so list before trying again.
            """)
    }
}
