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

/// Hench texts first and follows through (docs/hench-proactive.md): when new mail is worth it, when a follow-up comes
/// due, when something it watches for happens, and with a morning brief. Each time it runs a turn of the planner's in
/// Hench's hidden conversation of its own, which answers `[quiet]`, the text to send, or `[do]` to do what they asked.
/// A text goes to the main thread as a message from Hench (a notification, through Hench Cloud), and the main
/// conversation hears of it with its next turn. Work they asked for later runs in the main thread, as theirs would. It
/// never makes the person wait: it runs only while Hench is free, and their message stops a turn of its own (the same
/// news is tried again later).
///
/// - New mail: what isn't obviously bulk is looked at within about two minutes of reaching Mail (what comes in
///   together, in one turn); at most one such turn every 30 seconds, none in quiet hours (it waits for the morning), and at most six texts about mail a day.
/// - Follow-ups: a reminder they asked for goes out at its time, in quiet hours too, and so does work they asked for at
///   a time (kind task); a check of Hench's own, and a watch's check, wait out quiet hours.
/// - The morning brief: once a day at their time (8:00 unless they change it), what the day holds.
/// - "Text me first" off: no mail, no checks and no brief; reminders, work and watches they asked for still go on.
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

        public init(quietFrom: Int = 22 * 60 + 30, quietUntil: Int = 7 * 60 + 30, mailBatch: TimeInterval = 5, mailGap: TimeInterval = 30,
                    mailTextsPerDay: Int = 6, settle: TimeInterval = 15, lookEvery: TimeInterval = 15,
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
        /// The last day a brief was sent (or skipped).
        var lastBrief: String?
    }

    enum Work {
        case followUps([FollowUp])
        case mail([ProactiveMail], since: Date)
        /// Work they asked for at a time (kind task), or a watch's next step: done in the main thread.
        case task(FollowUp)
        case brief
    }

    /// The setting "Text me first" (on unless turned off).
    public static let textsFirstKey = "TextsFirst"
    /// The morning brief: on unless turned off (it needs "Text me first"), and when, in minutes after local midnight.
    public static let morningBriefKey = "MorningBrief"
    public static let morningBriefAtKey = "MorningBriefAt"
    public static let morningBriefDefault = 8 * 60
    /// A brief not sent within this long of its time (the computer was asleep, Hench busy) is skipped for the day.
    static let briefWindow = 4 * 60
    /// What a check answers to do what they asked: it's followed by a line for them, saying what Hench will do.
    public static let doIt = "[do]"
    public static var defaultFile: URL { HostPaths.supportDirectory.appendingPathComponent("proactive.json") }
    /// What a turn answers when it isn't worth texting.
    public static let quiet = "[quiet]"
    /// The tools a turn of Hench's own gets: reading (their mail, calendar, files, the web in Hench's own browser),
    /// follow-ups, and saving an email draft for them to look over. Nothing that sends, buys, deletes or drives an app.
    public static let tools = [
        "calendar_events", "contacts_search", "email_draft", "email_read", "email_search", "email_status", "file_list", "file_read",
        "file_search", "file_stat", "follow_up", "messages_read", "notes_read", "reminders_list", "web_open", "web_read",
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

    // MARK: The morning brief

    /// Whether the brief is on, and its time in minutes after local midnight.
    public func morningBrief() -> (on: Bool, at: Int) {
        Self.morningBrief(defaults)
    }

    public nonisolated static func morningBrief(_ defaults: UserDefaults) -> (on: Bool, at: Int) {
        let at = defaults.object(forKey: morningBriefAtKey) as? Int ?? morningBriefDefault
        return (defaults.object(forKey: morningBriefKey) as? Bool ?? true, (0..<(24 * 60)).contains(at) ? at : morningBriefDefault)
    }

    /// Whether the brief is due now: today's not sent, its time has come, and it's still within four hours of it.
    private func briefDue(_ now: Date) -> Bool {
        let brief = morningBrief()
        guard on, brief.on, state.lastBrief != state.day else { return false }
        let minute = minuteOfDay(now)
        guard minute >= brief.at else { return false }
        if minute >= brief.at + Self.briefWindow {
            // Missed (the computer was asleep, Hench busy all morning): not this late; tomorrow's comes on time.
            state.lastBrief = state.day
            save()
            return false
        }
        return true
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

    /// What to do now, if anything: work they asked for first, then follow-ups, the brief, and mail.
    private func nextWork(now: Date, settled: Bool, quiet: Bool) async -> Work? {
        var due = await followUps.due(now)
        if !on {
            // Hench's own checks need "Text me first": those due are dropped. What they asked for still goes on.
            let checks = due.filter { $0.kind == .check }
            if !checks.isEmpty { await followUps.remove(Set(checks.map(\.id))) }
            due = due.filter { $0.kind != .check }
        }
        if let task = due.first(where: { $0.kind == .task }) { return .task(task) }
        let ready = due.filter { $0.kind == .reminder || (settled && !quiet) }
        if !ready.isEmpty { return .followUps(ready) }
        if settled, briefDue(now) { return .brief }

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
        if case .task(let item) = work {
            await startWork(item, now: start)
            return
        }
        let end = await coordinator.proactiveTurn(request(for: work, now: start), tools: Self.tools)
        switch (work, end) {
        case (.task, _):
            break
        case (.brief, .busy), (.brief, .interrupted):
            // The person came first: the brief waits for the next look.
            break
        case (.brief, .answered(let answer)):
            state.lastBrief = state.day
            save()
            if let text = Self.textToSend(answer) { await post(text) }
        case (.brief, .failed(let reason)):
            state.lastBrief = state.day
            save()
            log.error("The morning brief failed: \(reason, privacy: .public)")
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
            if let action = Self.action(answer), let watch = items.first(where: { $0.kind == .watch && $0.then != nil }) {
                // Time to do what they asked: the watch is over, and the work waits for Hench to be free.
                let others = Set(items.map(\.id)).subtracting([watch.id])
                await followUps.advance(others, now: start)
                await followUps.remove([watch.id])
                await queueWork(for: watch, saying: action, now: start)
                await remind(items)
                return
            }
            await followUps.advance(Set(items.map(\.id)), now: start)
            if let text = Self.textToSend(answer) {
                await post(text)
            } else {
                await remind(items)
            }
        case (.followUps(let items), .failed(let reason)):
            log.error("A turn about \(items.count) follow-ups failed: \(reason, privacy: .public)")
            await followUps.advance(Set(items.map(\.id)), now: start)
            await remind(items)
        }
    }

    /// Work they asked for, now: Hench says what it's doing and starts on it in the main thread. While it is busy, the
    /// work stays due and is tried at the next look.
    private func startWork(_ item: FollowUp, now: Date) async {
        let request = """
        [From Hench, not from them: they asked you (\(FollowUpTime.phrase(item.createdAt, now: now, timeZone: rules.timeZone))) to \
        do this now: \(item.about)
        Do it, as you would if they had just asked, then tell them in a line or two what you did. Anything risky still \
        waits for their approval.]
        """
        do {
            guard try await coordinator.startOwnWork(request, announce: item.announcement ?? "Doing what you asked: \(item.about)") else { return }
            await followUps.remove([item.id])
        } catch {
            // Claude isn't ready: tell them, rather than leave it undone without a word.
            log.error("Could not start work they asked for: \(String(describing: error), privacy: .public)")
            await followUps.remove([item.id])
            await post("I couldn't do what you asked for now (\(item.about)): \((error as? LinkError)?.message ?? "Claude isn't ready").")
        }
    }

    /// A watch came to what they asked for: its `then` becomes work due now.
    private func queueWork(for watch: FollowUp, saying line: String, now: Date) async {
        let about = "\(watch.then ?? watch.about) (they asked for this when: \(watch.about))"
        do {
            var item = try await followUps.schedule(at: now, about: String(about.prefix(1000)), kind: .task, now: watch.createdAt)
            item.announcement = line
            await followUps.replace(item)
        } catch {
            await post(line)
        }
    }

    /// What a check said to do, if it answered `[do]`: the line for them that follows it (or a plain one).
    static func action(_ answer: String) -> String? {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased().hasPrefix(doIt) else { return nil }
        let line = text.dropFirst(doIt.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? "On it." : line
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

    func minuteOfDay(_ date: Date) -> Int {
        let parts = FollowUpTime.calendar(rules.timeZone).dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    func isQuiet(_ date: Date) -> Bool {
        let minute = minuteOfDay(date)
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
        them in your text, and do it when they answer. You may save an email draft (email_draft) for them to look over, \
        and say so.
        """
        switch work {
        case .task:
            return ""
        case .brief:
            let at = morningBrief().at
            return """
            [From Hench, not from them: it's time for their morning brief (each day at \(String(format: "%d:%02d", at / 60, at % 60))).
            Look at what today holds: their calendar today (calendar_events), email from the last day that needs them, \
            not newsletters, receipts or notifications (email_search, email_read), texts waiting on their reply \
            (messages_read), reminders due today or overdue \
            (reminders_list), and what you're watching or following up on for them (follow_up list). If their mail shows \
            a bill or renewal due soon, or a flight today or tomorrow, say so. Where a reply is plainly needed, you may \
            draft it (email_draft) and offer to send it.
            Answer with the brief: a few short lines, the most important first, in your voice; they see only that. \
            Leave out what doesn't need them. If there's truly nothing worth saying, answer exactly \(Self.quiet). \(limits)]
            """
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
                line += "\n(id for email_read: \(message.id)\(message.messageID.map { "; in Gmail: search_threads rfc822msgid:\($0)" } ?? ""))"
                lines.append(line)
            }
            lines.append("""

            Is any of it worth texting them about now? If not, answer exactly \(Self.quiet). If it is, answer with the \
            text to send them: short, in your voice; they see only that. You may read more first (email_read, Gmail's \
            tools, your memory, the web).
            Mail about plans of theirs is worth it: a flight, a booking, a reservation, tickets, an appointment. Read it \
            first for the details. Then say what it is in a line, and offer, as a question, what they'd want next: \
            adding it to their calendar if it isn't there yet (calendar_events), and the obvious next thing (for a \
            flight: somewhere to stay there, a way to the airport; for a dinner booking: how to get there). Don't do any \
            of it yet: they'll answer. Not worth it: what they've dealt with already (they've replied since, it's in \
            their calendar already). \(limits)]
            """)
            return lines.joined(separator: "\n")
        case .followUps(let items):
            var lines = ["[From Hench, not from them: \(items.count == 1 ? "a follow-up is" : "follow-ups are") due."]
            for item in items {
                let set = FollowUpTime.phrase(item.createdAt, now: now, timeZone: zone)
                let due = FollowUpTime.phrase(item.at, now: now, timeZone: zone)
                switch item.kind {
                case .reminder:
                    lines.append("- A reminder they asked for (set \(set), for \(due)): \(item.about)")
                case .check, .task:
                    lines.append("- Something you said you'd check back on (set \(set), for \(due)): \(item.about)")
                case .watch:
                    var line = "- Something they asked you to watch for (since \(set)"
                    if let every = item.every { line += ", checked every \(FollowUpTime.span(every))" }
                    if let until = item.until { line += ", until \(FollowUpTime.phrase(until, now: now, timeZone: zone))" }
                    line += "; id \(item.id)): \(item.about)"
                    if let then = item.then { line += "\n  When it's time, they asked you to: \(then)" }
                    if item.isLastCheck { line += "\n  This is its last check." }
                    lines.append(line)
                }
            }
            let checks = items.contains { $0.kind == .check }, reminders = items.contains { $0.kind == .reminder }
            let watches = items.filter { $0.kind == .watch }
            let lastWatch = watches.contains { $0.isLastCheck }
            var ask = "\nAnswer with the text to send them: short, in your voice; they see only that."
            if reminders { ask += " Remind them, with anything useful you know." }
            if checks { ask += " For a check, look first (their email, your memory, the web); leave it out if it turns up nothing worth telling them." }
            if !watches.isEmpty {
                ask += """
                 For a watch, check it now: their email, your memory, the web (web search, or web_open and web_read in \
                Hench's browser). If it has happened, tell them, and end the watch: follow_up cancel with its id. If not \
                yet, leave it out\(lastWatch ? ", unless it's the last check: then tell them how it stands and ask what they'd like to do" : "").
                """
                if watches.contains(where: { $0.then != nil }) {
                    ask += """
                     If it's time to do what they asked you to (it has happened, or the time they gave has come), answer \
                    \(Self.doIt) and then a line for them saying what you're about to do: Hench starts on it right after, \
                    with everything you can do in a conversation with them.
                    """
                }
            }
            if !reminders && !lastWatch { ask += " If none of it is worth telling them now, answer exactly \(Self.quiet)." }
            lines.append(ask + " " + limits + "]")
            return lines.joined(separator: "\n")
        }
    }
}
