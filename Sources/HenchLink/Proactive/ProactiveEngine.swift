import Foundation
import HostEngine
import HostKit

/// Whether Hench is busy with the person, as the proactive engine sees it.
public struct LinkActivity: Equatable, Sendable {
    /// A turn of theirs is running, or messages of theirs wait for one.
    public var busy: Bool
    /// Their turns started since launch: a change means Hench was busy, even if it no longer is.
    public var turns: Int
}

/// What a turn of Hench's own came to.
public enum ProactiveTurnEnd: Equatable, Sendable {
    /// Its last words: the text to send, or `[quiet]`.
    case answered(String)
    /// Stopped: the person's message came first.
    case interrupted
    case failed(String)
    /// Not started: Hench was busy.
    case busy
}

/// Hench texts first (docs/hench-proactive.md): when new mail is worth it, and when a follow-up comes due. Each time it
/// runs a turn of the planner's in Hench's hidden conversation of its own, which answers `[quiet]` or the text to send.
/// A text goes to the main thread as a message from Hench (a notification, through Hench Cloud), and the main
/// conversation hears of it with its next turn. It never makes the person wait: it runs only while Hench is free, and
/// their message stops it (the same news is tried again later).
///
/// - New mail: what isn't obviously bulk is gathered for two minutes, then looked at in one turn; at most one such
///   turn every ten minutes, none in quiet hours (it waits for the morning), and at most six texts about mail a day.
/// - Follow-ups: a reminder they asked for goes out at its time, in quiet hours too; a check of Hench's own waits out
///   quiet hours, as mail does.
/// - "Text me first" off: no mail and no checks; reminders they asked for still go out.
public actor ProactiveEngine {
    public struct Rules: Sendable {
        /// Quiet hours, in minutes after local midnight.
        public var quietFrom: Int
        public var quietUntil: Int
        /// New mail is gathered this long, from the first message, before Hench looks at it.
        public var mailBatch: TimeInterval
        /// The least time between two turns about mail.
        public var mailGap: TimeInterval
        /// The most texts about mail in a day.
        public var mailTextsPerDay: Int
        /// How long Hench must have been free before it texts first (a reminder keeps its time).
        public var settle: TimeInterval
        /// How often it looks.
        public var lookEvery: TimeInterval
        public var timeZone: TimeZone

        public init(quietFrom: Int = 22 * 60 + 30, quietUntil: Int = 7 * 60 + 30, mailBatch: TimeInterval = 120, mailGap: TimeInterval = 600,
                    mailTextsPerDay: Int = 6, settle: TimeInterval = 60, lookEvery: TimeInterval = 15,
                    timeZone: TimeZone = .autoupdatingCurrent) {
            self.quietFrom = quietFrom; self.quietUntil = quietUntil; self.mailBatch = mailBatch; self.mailGap = mailGap
            self.mailTextsPerDay = mailTextsPerDay; self.settle = settle; self.lookEvery = lookEvery; self.timeZone = timeZone
        }
    }

    /// What it keeps between runs.
    struct State: Codable, Equatable {
        /// New mail not looked at yet, oldest first, and when the first of it came.
        var mail: [ProactiveMail] = []
        var mailSince: Date?
        var lastMailTurn: Date?
        /// Texts about mail sent on `day` (local, yyyy-MM-dd).
        var day = ""
        var mailTexts = 0
    }

    enum Work {
        case followUps([FollowUp])
        case mail([ProactiveMail], since: Date)
    }

    /// The setting "Text me first" (on unless turned off).
    public static let textsFirstKey = "TextsFirst"
    public static var defaultFile: URL { HostPaths.supportDirectory.appendingPathComponent("proactive.json") }
    /// What a turn answers when it isn't worth texting.
    public static let quiet = "[quiet]"
    /// The tools a turn of Hench's own gets: reading, and follow-ups. Nothing that sends, buys, deletes or drives an app.
    public static let tools = [
        "calendar_events", "contacts_search", "email_read", "email_search", "email_status", "file_list", "file_read", "file_search",
        "file_stat", "follow_up", "reminders_list",
    ]
    /// The most new messages one turn is told about, and the most kept waiting.
    static let mailPerTurn = 15
    static let mailKept = 50

    private let coordinator: LinkCoordinator
    public nonisolated let followUps: FollowUpStore
    private let mail: ProactiveMailSource?
    private let file: URL
    private let defaults: UserDefaults
    private let rules: Rules
    private let now: @Sendable () -> Date
    private let log = HostLog.logger("proactive")
    private var state: State
    private var on: Bool
    private var loop: Task<Void, Never>?
    private var watching = false
    private var turning = false
    /// When Hench was last seen busy with the person, and their turns counted then.
    private var busyAt: Date?
    private var turnsSeen: Int?

    public init(coordinator: LinkCoordinator, followUps: FollowUpStore, mail: ProactiveMailSource?, file: URL = ProactiveEngine.defaultFile,
                defaults: UserDefaults = .standard, rules: Rules = Rules(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.coordinator = coordinator; self.followUps = followUps; self.mail = mail; self.file = file; self.defaults = defaults
        self.rules = rules; self.now = now
        on = defaults.object(forKey: Self.textsFirstKey) as? Bool ?? true
        state = readPrivately(State.self, from: file) ?? State()
        if !on {
            state.mail = []
            state.mailSince = nil
        }
    }

    // MARK: Running

    /// Starts watching the inboxes (with "Text me first" on) and looking every few seconds.
    public func start() async {
        guard loop == nil else { return }
        await watchMail(on)
        let every = rules.lookEvery
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                await self.look()
            }
        }
    }

    public func stop() async {
        loop?.cancel()
        loop = nil
        await watchMail(false)
        save()
    }

    private func watchMail(_ wanted: Bool) async {
        guard let mail, wanted != watching else { return }
        watching = wanted
        if wanted {
            await mail.start { [weak self] new in await self?.mailArrived(new) }
        } else {
            await mail.stop()
        }
    }

    // MARK: The setting

    public var textsFirst: Bool { on }

    /// Turns "Text me first" on or off. Off: the inboxes aren't watched, mail waiting is dropped, and only reminders
    /// they asked for go out.
    public func setTextsFirst(_ value: Bool) async {
        guard value != on else { return }
        on = value
        defaults.set(value, forKey: Self.textsFirstKey)
        if !value {
            state.mail = []
            state.mailSince = nil
            save()
        }
        if loop != nil { await watchMail(value) }
    }

    // MARK: New mail

    /// New messages in the inboxes: what isn't obviously bulk waits for the next turn about mail.
    public func mailArrived(_ messages: [ProactiveMail]) {
        guard on else { return }
        var known = Set(state.mail.map(\.id))
        let worth = messages.filter { !$0.looksBulk && known.insert($0.id).inserted }
        guard !worth.isEmpty else { return }
        state.mail = Array((state.mail + worth).suffix(Self.mailKept))
        if state.mailSince == nil { state.mailSince = now() }
        save()
    }

    // MARK: Looking

    /// One look: a follow-up due, or new mail gathered long enough, gets a turn of its own, when Hench is free.
    public func look() async {
        guard !turning else { return }
        turning = true
        defer { turning = false }
        let now = self.now()
        startDay(now)
        let activity = await coordinator.activity()
        if activity.busy || (turnsSeen != nil && turnsSeen != activity.turns) { busyAt = now }
        turnsSeen = activity.turns
        guard !activity.busy else { return }
        let settled = busyAt.map { now.timeIntervalSince($0) >= rules.settle } ?? true
        guard let work = await nextWork(now: now, settled: settled, quiet: isQuiet(now)) else { return }
        await run(work, at: now)
    }

    /// What to do now, if anything: follow-ups first, then mail.
    private func nextWork(now: Date, settled: Bool, quiet: Bool) async -> Work? {
        var due = await followUps.due(now)
        if !on {
            // Hench's own checks need "Text me first": those due are dropped. Reminders they asked for still go.
            let checks = due.filter { $0.kind == .check }
            if !checks.isEmpty { await followUps.remove(Set(checks.map(\.id))) }
            due = due.filter { $0.kind == .reminder }
        }
        let ready = due.filter { $0.kind == .reminder || (settled && !quiet) }
        if !ready.isEmpty { return .followUps(ready) }

        guard on, !state.mail.isEmpty, let since = state.mailSince else { return nil }
        if state.mailTexts >= rules.mailTextsPerDay {
            // Enough texts about mail for today: the rest waits for them to look themselves.
            state.mail = []
            state.mailSince = nil
            save()
            return nil
        }
        guard settled, !quiet, now.timeIntervalSince(since) >= rules.mailBatch,
              state.lastMailTurn.map({ now.timeIntervalSince($0) >= rules.mailGap }) ?? true else { return nil }
        let messages = state.mail
        state.mail = []
        state.mailSince = nil
        save()
        return .mail(messages, since: since)
    }

    private func run(_ work: Work, at start: Date) async {
        let end = await coordinator.proactiveTurn(request(for: work, now: start), tools: Self.tools)
        switch (work, end) {
        case (.mail(let messages, let since), .busy), (.mail(let messages, let since), .interrupted):
            // The person came first: the same mail waits for the next look.
            let later = Set(state.mail.map(\.id))
            state.mail = Array((messages.filter { !later.contains($0.id) } + state.mail).suffix(Self.mailKept))
            state.mailSince = min(since, state.mailSince ?? since)
            save()
        case (.followUps, .busy), (.followUps, .interrupted):
            // Still due: the next look tries again.
            break
        case (.mail, .answered(let answer)):
            state.lastMailTurn = start
            if let text = Self.textToSend(answer), await post(text) { state.mailTexts += 1 }
            save()
        case (.mail(let messages, _), .failed(let reason)):
            state.lastMailTurn = start
            save()
            log.error("A turn about \(messages.count) new messages failed: \(reason, privacy: .public)")
        case (.followUps(let items), .answered(let answer)):
            await followUps.remove(Set(items.map(\.id)))
            if let text = Self.textToSend(answer) {
                await post(text)
            } else {
                await remind(items)
            }
        case (.followUps(let items), .failed(let reason)):
            log.error("A turn about \(items.count) follow-ups failed: \(reason, privacy: .public)")
            await followUps.remove(Set(items.map(\.id)))
            await remind(items)
        }
    }

    /// A reminder they asked for always reaches them: plainly, when the planner didn't write it.
    private func remind(_ items: [FollowUp]) async {
        let reminders = items.filter { $0.kind == .reminder }.map(\.about)
        guard !reminders.isEmpty else { return }
        await post(reminders.count == 1 ? "Reminder: \(reminders[0])" : "Reminders:\n" + reminders.map { "- \($0)" }.joined(separator: "\n"))
    }

    @discardableResult
    private func post(_ text: String) async -> Bool {
        do {
            try await coordinator.post(text)
            return true
        } catch {
            log.error("Could not post a text of Hench's own: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// The text to send, or nil when the turn answered `[quiet]` (or nothing).
    static func textToSend(_ answer: String) -> String? {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.lowercased().contains(quiet) else { return nil }
        return text
    }

    // MARK: Time

    func isQuiet(_ date: Date) -> Bool {
        let parts = FollowUpTime.calendar(rules.timeZone).dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let from = rules.quietFrom, until = rules.quietUntil
        if from == until { return false }
        return from < until ? (minute >= from && minute < until) : (minute >= from || minute < until)
    }

    private func startDay(_ now: Date) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = rules.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: now)
        guard day != state.day else { return }
        state.day = day
        state.mailTexts = 0
        save()
    }

    private func save() {
        do {
            try writePrivately(state, to: file, readable: true)
        } catch {
            log.error("Could not save what texting first keeps: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: What a turn is told

    func request(for work: Work, now: Date) -> String {
        let zone = rules.timeZone
        let limits = """
        Don't send, reply, buy, delete or change anything now, and don't use their apps: if something needs doing, ask \
        them in your text, and do it when they answer.
        """
        switch work {
        case .mail(let all, _):
            let shown = all.suffix(Self.mailPerTurn)
            var lines = ["[From Hench, not from them: new email came in, oldest first."]
            if all.count > shown.count { lines.append("(\(all.count - shown.count) earlier messages aren't shown.)") }
            for message in shown {
                var line = "\nFrom \(message.from), in their \(message.account) inbox"
                if let date = message.date { line += ", \(FollowUpTime.phrase(date, now: now, timeZone: zone))" }
                line += "\nSubject: \(message.subject.isEmpty ? "(none)" : StepDescriber.trim(message.subject, 200))"
                let start = message.snippet.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                if !start.isEmpty { line += "\nIt starts: \(start.count > 300 ? String(start.prefix(299)) + "…" : start)" }
                line += "\n(id for email_read: \(message.id))"
                lines.append(line)
            }
            lines.append("""

            Is any of it worth texting them about now? If not, answer exactly \(Self.quiet). If it is, answer with the \
            text to send them: short, in your voice; they see only that. You may read more first (email_read, your \
            memory, the web). \(limits)]
            """)
            return lines.joined(separator: "\n")
        case .followUps(let items):
            var lines = ["[From Hench, not from them: \(items.count == 1 ? "a follow-up is" : "follow-ups are") due."]
            for item in items {
                let set = FollowUpTime.phrase(item.createdAt, now: now, timeZone: zone)
                let due = FollowUpTime.phrase(item.at, now: now, timeZone: zone)
                lines.append(item.kind == .reminder
                    ? "- A reminder they asked for (set \(set), for \(due)): \(item.about)"
                    : "- Something you said you'd check back on (set \(set), for \(due)): \(item.about)")
            }
            let checks = items.contains { $0.kind == .check }, reminders = items.contains { $0.kind == .reminder }
            var ask = "\nAnswer with the text to send them: short, in your voice; they see only that."
            if reminders { ask += " Remind them, with anything useful you know." }
            if checks {
                ask += " For a check, look first (their email, your memory, the web); leave it out if it turns up nothing worth telling them"
                ask += reminders ? "." : ", and if so answer exactly \(Self.quiet)."
            }
            lines.append(ask + " " + limits + "]")
            return lines.joined(separator: "\n")
        }
    }
}
