import Foundation
import HostKit
import MacScripting

/// New mail in the inboxes, for messages Hench starts itself ("Sam just wrote about Friday"). While Mail is running and
/// Hench may control it, each look asks Mail for inbox messages received since the watermark (the newest arrival seen);
/// it never starts Mail unless told to. The watermark, and the messages seen just before it, are kept in Hench's
/// support folder, so a restart neither repeats nor loses mail. The first look only sets the watermark: mail already
/// there isn't new.
///
/// Mail's received date comes from the server, and accounts sync at different times, so a message can turn up a
/// little after newer ones: each look reaches `lookback` before the watermark and skips messages already seen there.
/// A look returns at most `batch` messages, the newest.
public actor MailWatcher {
    public struct State: Codable, Equatable, Sendable {
        /// The newest received date seen.
        public var watermark: Date
        /// Messages seen within `lookback` of the watermark: their ids (tokens) and received dates.
        public var seen: [String: Date]

        public init(watermark: Date, seen: [String: Date] = [:]) {
            self.watermark = watermark; self.seen = seen
        }
    }

    public static var defaultFile: URL { HostPaths.supportDirectory.appendingPathComponent("mail-watcher.json") }

    let mail: MailScripting
    let file: URL
    let lookback: TimeInterval
    let batch: Int
    let launchesMail: Bool
    let now: @Sendable () -> Date
    private var loop: Task<Void, Never>?

    public init(mail: MailScripting, file: URL = MailWatcher.defaultFile, lookback: TimeInterval = 15 * 60, batch: Int = 25,
                launchesMail: Bool = false, now: @escaping @Sendable () -> Date = { Date() }) {
        self.mail = mail; self.file = file; self.lookback = lookback; self.batch = batch; self.launchesMail = launchesMail; self.now = now
    }

    /// One look: the messages new since the last, oldest first. Nothing while Mail isn't running (unless the watcher
    /// may start it) or Hench isn't allowed to control it.
    public func check() async throws -> [MailEnvelope] {
        let availability = mail.availability()
        guard availability.installed, availability.control != .refused, availability.control != .notAsked else { return [] }
        if !availability.running {
            guard launchesMail else { return [] }
            try await mail.launch()
        }
        let saved = load()
        let state = saved ?? State(watermark: now())
        let found = try await mail.search(MailSearch(since: state.watermark.addingTimeInterval(-lookback), limit: batch))
        let next = Self.advance(state, with: found.messages, lookback: lookback)
        if next.state != saved { try save(next.state) }
        return saved == nil ? [] : next.new
    }

    /// What is new against `state` (not seen, and received no earlier than `lookback` before the watermark), oldest
    /// first, and the state after it.
    public static func advance(_ state: State, with messages: [MailEnvelope], lookback: TimeInterval) -> (new: [MailEnvelope], state: State) {
        let floor = state.watermark.addingTimeInterval(-lookback)
        var tokens = Set<String>()
        let new = messages.filter { message in
            guard let date = message.date, date >= floor else { return false }
            return state.seen[message.id.token] == nil && tokens.insert(message.id.token).inserted
        }.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
        var next = state
        for message in new { next.seen[message.id.token] = message.date }
        next.watermark = max(state.watermark, new.compactMap(\.date).max() ?? state.watermark)
        let keepFrom = next.watermark.addingTimeInterval(-lookback)
        next.seen = next.seen.filter { $0.value >= keepFrom }
        return (new, next)
    }

    /// Looks every `interval` seconds until `stop`, and as soon as the inboxes' unread count changes, which it asks
    /// Mail for every `ring` seconds (Mail answers that at once, where a look searches the inboxes for seconds): new
    /// mail reaches `onNew` within seconds of Mail getting it. A failed look is logged and tried again next time.
    public func start(every interval: TimeInterval = 60, ring: TimeInterval = 3,
                      onNew: @escaping @Sendable ([MailEnvelope]) async -> Void) {
        guard loop == nil else { return }
        let pause = max(0.5, min(ring, interval))
        loop = Task { [weak self] in
            var lastLook: Date?
            var unread: Int?
            var heard = false
            while !Task.isCancelled {
                guard let self else { return }
                let asked = Date()
                let count = await self.unreadCount()
                if count != nil, !heard {
                    heard = true
                    let ms = Int(Date().timeIntervalSince(asked) * 1000)
                    HostLog.logger("mail").info("Mail answers the unread count in \(ms, privacy: .public) ms: new mail is looked at as it comes")
                }
                let now = Date()
                let due = lastLook.map { now.timeIntervalSince($0) >= interval } ?? true
                if due || (count != nil && unread != nil && count != unread) {
                    lastLook = now
                    await self.look(onNew)
                }
                if count != nil { unread = count }
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            }
        }
    }

    /// The inboxes' unread count while Mail runs and Hench may control it: it never starts Mail or asks for this.
    func unreadCount() async -> Int? {
        let availability = mail.availability()
        guard availability.installed, availability.running, availability.control != .refused, availability.control != .notAsked else {
            return nil
        }
        return try? await mail.inboxUnreadCount()
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    func look(_ onNew: @Sendable ([MailEnvelope]) async -> Void) async {
        do {
            let new = try await check()
            if !new.isEmpty { await onNew(new) }
        } catch {
            HostLog.logger("mail").error("Looking for new mail failed: \(HostError.from(error).message, privacy: .public)")
        }
    }

    // MARK: The watermark file

    func load() -> State? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(State.self, from: data)
    }

    func save(_ state: State) throws {
        try HostPaths.ensureDirectory(file.deletingLastPathComponent())
        try JSONEncoder().encode(state).write(to: file, options: .atomic)
    }
}
