import AppKit
import Contacts
import EventKit
import Foundation
import MacData

/// Keeps the context store current: reads each source when it's due (calendar and reminders every five minutes and a
/// few seconds after they change, contacts every half hour and when they change, what's been opened every ten
/// minutes), and follows which app is in front. Runs only in the app. The "what's going on" block for a message is
/// made from what's stored, without waiting on a read, so starting a message never waits on it.
public actor ContextKeeper {
    public struct Source: Sendable {
        public var collector: any ContextCollector
        /// How often it's read when nothing says it changed.
        public var every: TimeInterval
        /// What it's called to the person ("Calendar").
        public var label: String
        /// Whether reading it needs something the person allows (shown as "can't see yet" when not allowed).
        public var needsPermission: Bool

        public init(_ collector: any ContextCollector, every: TimeInterval, label: String, needsPermission: Bool = true) {
            self.collector = collector; self.every = every; self.label = label; self.needsPermission = needsPermission
        }
    }

    /// Says each distinct problem once (a source read every few minutes would otherwise repeat it).
    public final class Problems: @unchecked Sendable {
        private let lock = NSLock()
        private var said = Set<String>()
        let log: @Sendable (String) -> Void
        init(log: @escaping @Sendable (String) -> Void) { self.log = log }
        public func report(_ problem: String) {
            guard lock.withLock({ said.insert(problem).inserted }) else { return }
            log("Context: \(problem)")
        }
    }

    /// Contacts first: texts are named from them.
    public static func standard(store: ContextStore, problems: Problems? = nil) -> [Source] {
        [Source(ContactsCollector(), every: 30 * 60, label: "Contacts"),
         Source(CalendarCollector(), every: 5 * 60, label: "Calendar"),
         Source(RemindersCollector(), every: 5 * 60, label: "Reminders"),
         Source(MessagesCollector(names: { ContactNames(store.current(.person)) }), every: 2 * 60, label: "Messages (Full Disk Access)"),
         Source(MailCollector(), every: 3 * 60, label: "Mail (Full Disk Access)"),
         Source(NotesCollector(), every: 15 * 60, label: "Notes (Full Disk Access)"),
         Source(BrowsingCollector(report: { problems?.report($0) }), every: 5 * 60, label: "Browsing (Full Disk Access)"),
         Source(RecentUseCollector(), every: 10 * 60, label: "Recent files", needsPermission: false)]
    }

    /// What the block reads without waiting on the actor.
    final class Shared: @unchecked Sendable {
        private let lock = NSLock()
        private var _unreadable: [String] = []
        private var _front: (name: String, pid: pid_t)?
        var unreadable: [String] { get { lock.withLock { _unreadable } } set { lock.withLock { _unreadable = newValue } } }
        var front: (name: String, pid: pid_t)? { get { lock.withLock { _front } } set { lock.withLock { _front = newValue } } }
    }

    public nonisolated let store: ContextStore
    nonisolated let shared = Shared()
    private let sources: [Source]
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void
    private var lastRead: [String: Date] = [:]
    private var dirty: Set<String> = []
    private var unreadable: Set<String> = []
    private var loop: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var reading: Task<Void, Never>?

    /// `log` hears what each read changed.
    public init(store: ContextStore, sources: [Source]? = nil, now: @escaping @Sendable () -> Date = { Date() },
                log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.store = store
        self.sources = sources ?? Self.standard(store: store, problems: Problems(log: log))
        self.now = now
        self.log = log
    }

    /// `~/Hench/context`.
    public init(home: HenchHome, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.init(store: ContextStore(directory: home.context), log: log)
    }

    public func start() async {
        guard loop == nil else { return }
        let center = NotificationCenter.default
        let watch: @Sendable (Notification.Name, [String]) -> NSObjectProtocol = { [weak self] name, names in
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                Task { await self.changed(names) }
            }
        }
        observers = [watch(.EKEventStoreChanged, ["calendar", "reminders"]), watch(.CNContactStoreDidChange, ["contacts"])]
        let shared = shared
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            shared.front = app.localizedName.map { ($0, app.processIdentifier) }
        })
        shared.front = await MainActor.run {
            NSWorkspace.shared.frontmostApplication.flatMap { app in app.localizedName.map { ($0, app.processIdentifier) } }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.readDue()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers = []
    }

    /// A source changed: read it after a moment, so a burst of changes is one read.
    func changed(_ names: [String]) {
        dirty.formUnion(names)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            await self?.readDue()
        }
    }

    /// Reads every source that's due or changed, or all of them (`all`).
    public func readDue(all: Bool = false) async {
        while let reading { await reading.value }
        let due = sources.filter { source in
            let name = source.collector.source
            guard !all, let last = lastRead[name] else { return true }
            return dirty.contains(name) || now().timeIntervalSince(last) >= source.every
        }
        guard !due.isEmpty else { return }
        let task = Task { await self.read(due) }
        reading = task
        await task.value
        reading = nil
    }

    private func read(_ due: [Source]) async {
        for source in due {
            let name = source.collector.source
            let started = now()
            dirty.remove(name)
            let first = lastRead[name] == nil
            lastRead[name] = started
            if let result = await source.collector.collect(now: started) {
                unreadable.remove(name)
                let changes = store.reconcile(source: name, scope: result.scope, observed: result.observed, now: started)
                if first || !changes.isEmpty {
                    log("Context: read \(name), \(result.observed.count) items" + (changes.isEmpty ? "" : "; \(Self.tally(changes))"))
                }
            } else if source.needsPermission {
                if unreadable.insert(name).inserted { log("Context: can't read \(name) (not allowed)") }
            }
        }
        shared.unreadable = sources.filter { unreadable.contains($0.collector.source) }.map(\.label)
    }

    static func tally(_ changes: [ContextChange]) -> String {
        Dictionary(grouping: changes, by: \.what).sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.value.count) \($0.key.rawValue)" }.joined(separator: ", ")
    }

    /// The "what's going on" block for a message, with what changed after `since`; what's on the screen only while
    /// it's unlocked.
    public nonisolated func situation(since: Date?, screenLocked: Bool?, now: Date = Date()) -> String? {
        var live: Situation.Live?
        if screenLocked != true, let front = shared.front {
            live = Situation.Live(app: front.name, window: Situation.Live.windowTitle(pid: front.pid))
        }
        return Situation.make(facts: store.all(), changes: since.map { store.changes(since: $0) } ?? [], unreadable: shared.unreadable,
                              live: live, now: now)
    }

    /// Which sources were read, when, and how much they hold, for the app's window.
    public func summary() -> [(label: String, at: Date?, count: Int, allowed: Bool)] {
        let status = store.sourceStatus()
        return sources.map { source in
            let name = source.collector.source
            return (source.label, status[name]?.at, status[name]?.count ?? 0, !unreadable.contains(name))
        }
    }
}
