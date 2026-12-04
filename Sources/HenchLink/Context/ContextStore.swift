import Foundation

// Hench's context store (docs/hench-link.md, "Context"): what Hench has seen on the person's Mac (their calendars,
// reminders, contacts, recent files and apps), kept in ~/Hench/context with where each fact came from, when it was
// first seen and last confirmed, and whether it's still so. Collectors report everything a source holds within a
// scope; reconciling that against what's stored is the stale correction: new facts are added, changed ones updated
// (and what they were is logged), ones the source no longer has are marked gone, and ones whose time has passed are
// marked past. Gone and past facts are kept a while as history, then dropped.

/// What a fact is about.
public enum ContextKind: String, Codable, Sendable, CaseIterable {
    case event, reminder, person, document, app, conversation, email, note, page
}

/// One thing a collector saw: `ref` is the source's own id for it.
public struct ContextObservation: Sendable, Equatable {
    public var ref: String
    public var kind: ContextKind
    public var title: String
    public var details: [String: String]
    /// When it happens, is due, or was last used.
    public var start: Date?
    /// When it's over (events).
    public var end: Date?

    public init(ref: String, kind: ContextKind, title: String, details: [String: String] = [:], start: Date? = nil, end: Date? = nil) {
        self.ref = ref; self.kind = kind; self.title = title; self.details = details.filter { !$0.value.isEmpty }
        self.start = start; self.end = end
    }
}

/// What a collector's snapshot covers: a fact of its source inside the scope that the snapshot doesn't have is gone.
public struct ContextScope: Sendable {
    public var kinds: Set<ContextKind>
    /// For things in time: only facts that start in this range (nil: all of the kinds).
    public var during: ClosedRange<Date>?
    /// Changes aren't logged: for things that change all the time (when a file was last opened).
    public var quiet: Bool

    public init(kinds: Set<ContextKind>, during: ClosedRange<Date>? = nil, quiet: Bool = false) {
        self.kinds = kinds; self.during = during; self.quiet = quiet
    }

    func covers(_ fact: ContextFact) -> Bool {
        guard kinds.contains(fact.kind) else { return false }
        guard let during else { return true }
        return fact.start.map(during.contains) ?? false
    }
}

/// A fact, with its provenance.
public struct ContextFact: Codable, Sendable, Equatable, Identifiable {
    public enum Status: String, Codable, Sendable {
        /// The source has it, and its time hasn't passed.
        case current
        /// Its time has passed (an event that's over).
        case past
        /// The source no longer has it (cancelled, deleted, completed).
        case gone
    }

    /// "source:ref".
    public var id: String
    public var source: String
    public var ref: String
    public var kind: ContextKind
    public var title: String
    public var details: [String: String]
    public var start: Date?
    public var end: Date?
    public var firstSeen: Date
    public var lastConfirmed: Date
    public var changedAt: Date
    public var status: Status
    /// When it became past or gone.
    public var statusSince: Date?

    enum CodingKeys: String, CodingKey {
        case id, source, ref, kind, title, details, start, end, status
        case firstSeen = "first_seen", lastConfirmed = "last_confirmed", changedAt = "changed_at", statusSince = "status_since"
    }

    /// Whether its time is over by `now`.
    func over(_ now: Date) -> Bool {
        guard kind == .event, let finish = end ?? start else { return false }
        return finish < now
    }
}

/// A line in the change log.
public struct ContextChange: Codable, Sendable, Equatable {
    public enum What: String, Codable, Sendable { case added, changed, gone, past, back }

    public var at: Date
    public var what: What
    public var id: String
    public var source: String
    public var kind: ContextKind
    public var title: String
    public var start: Date?
    /// For a change: what was different before ("title: Standup; starts: Fri 4 Dec 14:30").
    public var before: String?
}

/// The facts, on disk in `directory` (facts.json, and changes.jsonl as the log).
public final class ContextStore: @unchecked Sendable {
    /// Gone and past facts are dropped after this long (people are kept while they're in Contacts).
    static let keepHistory: TimeInterval = 60 * 86_400
    /// What's stored is written at most this often when only confirmations changed (it's re-read from the Mac anyway).
    static let saveEvery: TimeInterval = 10 * 60
    /// Changes kept in memory, for "changed since".
    static let recentChanges = 500

    public let directory: URL
    private let lock = NSLock()
    private var facts: [String: ContextFact] = [:]
    private var recent: [ContextChange] = []
    /// When each source was last read, and how many current facts it gave.
    private var sources: [String: (at: Date, count: Int)] = [:]
    private var savedAt: Date?

    public init(directory: URL) {
        self.directory = directory
        load()
    }

    var factsURL: URL { directory.appendingPathComponent("facts.json") }
    var changesURL: URL { directory.appendingPathComponent("changes.jsonl") }

    // MARK: Reconciling

    /// Brings `source`'s facts in `scope` in line with what it reported now; returns what changed.
    @discardableResult
    public func reconcile(source: String, scope: ContextScope, observed: [ContextObservation], now: Date = Date()) -> [ContextChange] {
        let changes = lock.withLock { () -> [ContextChange] in
            var changes: [ContextChange] = []
            var seen = Set<String>()
            for observation in observed {
                let id = "\(source):\(observation.ref)"
                guard seen.insert(id).inserted else { continue }
                if var fact = facts[id] {
                    let before = Self.difference(fact, observation)
                    let wasGone = fact.status == .gone
                    fact.lastConfirmed = now
                    if before != nil {
                        fact.title = observation.title
                        fact.kind = observation.kind
                        fact.details = observation.details
                        fact.start = observation.start
                        fact.end = observation.end
                        fact.changedAt = now
                    }
                    let status: ContextFact.Status = fact.over(now) ? .past : .current
                    if status != fact.status { fact.status = status; fact.statusSince = status == .current ? nil : now }
                    facts[id] = fact
                    if wasGone { changes.append(Self.change(.back, fact, now)) }
                    else if let before { changes.append(Self.change(.changed, fact, now, before: before)) }
                } else {
                    var fact = ContextFact(id: id, source: source, ref: observation.ref, kind: observation.kind, title: observation.title,
                                           details: observation.details, start: observation.start, end: observation.end, firstSeen: now,
                                           lastConfirmed: now, changedAt: now, status: .current, statusSince: nil)
                    if fact.over(now) { fact.status = .past; fact.statusSince = now }
                    facts[id] = fact
                    changes.append(Self.change(.added, fact, now))
                }
            }
            // What the source didn't report, inside what it covers, is gone (a quiet source's is forgotten: it only
            // fell out of the window read); what's over is past.
            for (id, var fact) in facts where fact.source == source && !seen.contains(id) {
                if scope.quiet, scope.covers(fact) {
                    facts[id] = nil
                } else if fact.status != .gone, scope.covers(fact) {
                    fact.status = .gone
                    fact.statusSince = now
                    facts[id] = fact
                    changes.append(Self.change(.gone, fact, now))
                } else if fact.status == .current, fact.over(now) {
                    // Time passing isn't news: not logged.
                    fact.status = .past
                    fact.statusSince = now
                    facts[id] = fact
                }
            }
            // History is kept a while.
            for (id, fact) in facts where fact.source == source && fact.status != .current {
                if let since = fact.statusSince, now.timeIntervalSince(since) > Self.keepHistory { facts[id] = nil }
            }
            sources[source] = (now, facts.values.filter { $0.source == source && $0.status == .current }.count)
            let logged = scope.quiet ? [] : changes
            recent.append(contentsOf: logged)
            if recent.count > Self.recentChanges { recent.removeFirst(recent.count - Self.recentChanges) }
            return logged
        }
        let due = lock.withLock { () -> Bool in
            let due = savedAt.map { now.timeIntervalSince($0) >= Self.saveEvery || now < $0 } ?? true
            if due { savedAt = now }
            return due
        }
        if due || !changes.isEmpty { save(appending: changes) }
        return changes
    }

    /// What differs between a fact and a new observation of it, in words; nil when nothing does.
    static func difference(_ fact: ContextFact, _ observation: ContextObservation) -> String? {
        var parts: [String] = []
        if fact.title != observation.title { parts.append("title: \(fact.title)") }
        if fact.start != observation.start { parts.append("starts: \(fact.start.map(ContextDates.describe) ?? "no time")") }
        if fact.end != observation.end, fact.kind == .event { parts.append("ends: \(fact.end.map(ContextDates.describe) ?? "no time")") }
        for key in Set(fact.details.keys).union(observation.details.keys).sorted() where fact.details[key] != observation.details[key] {
            parts.append("\(key): \(fact.details[key] ?? "none")")
        }
        if fact.kind != observation.kind { parts.append("kind: \(fact.kind.rawValue)") }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    static func change(_ what: ContextChange.What, _ fact: ContextFact, _ now: Date, before: String? = nil) -> ContextChange {
        ContextChange(at: now, what: what, id: fact.id, source: fact.source, kind: fact.kind, title: fact.title, start: fact.start, before: before)
    }

    // MARK: Reading

    /// Every fact, any status.
    public func all() -> [ContextFact] { lock.withLock { Array(facts.values) } }

    /// The current facts of a kind.
    public func current(_ kind: ContextKind) -> [ContextFact] {
        lock.withLock { facts.values.filter { $0.kind == kind && $0.status == .current } }
    }

    public func fact(_ id: String) -> ContextFact? { lock.withLock { facts[id] } }

    /// The logged changes after `since`, oldest first.
    public func changes(since: Date) -> [ContextChange] { lock.withLock { recent.filter { $0.at > since } } }

    /// When each source was last read, and how many current facts it holds.
    public func sourceStatus() -> [String: (at: Date, count: Int)] { lock.withLock { sources } }

    /// Facts matching every word of `query`, current first, then nearest in time. A word matches the start of a word in
    /// the title or any detail ("acme" finds priya@acme.com, "me" their own card but not "home"); four or more digits
    /// match anywhere in the digits (a phone number however it's written).
    public func search(_ query: String, kinds: Set<ContextKind>? = nil, now: Date = Date(), limit: Int = 20) -> [ContextFact] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let found = lock.withLock {
            facts.values.filter { fact in
                guard kinds?.contains(fact.kind) ?? true else { return false }
                let text = ([fact.title] + fact.details.map { "\($0.key) \($0.value)" }).joined(separator: " ").lowercased()
                let tokens = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                let digits = text.filter(\.isNumber)
                return words.allSatisfy { word in
                    if word.count >= 4, word.allSatisfy(\.isNumber), digits.contains(word) { return true }
                    let parts = word.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                    // "priya@acme": each part starts a word, in order.
                    return !parts.isEmpty && parts.allSatisfy { part in tokens.contains { $0.hasPrefix(part) } }
                }
            }
        }
        let rank: (ContextFact.Status) -> Int = { $0 == .current ? 0 : $0 == .past ? 1 : 2 }
        return found.sorted { a, b in
            if rank(a.status) != rank(b.status) { return rank(a.status) < rank(b.status) }
            let da = a.start.map { abs($0.timeIntervalSince(now)) } ?? .infinity
            let db = b.start.map { abs($0.timeIntervalSince(now)) } ?? .infinity
            return da != db ? da < db : a.title < b.title
        }.prefix(limit).map { $0 }
    }

    // MARK: Disk

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: factsURL), let stored = try? decoder.decode([ContextFact].self, from: data) {
            facts = Dictionary(stored.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        }
        if let text = try? String(contentsOf: changesURL, encoding: .utf8) {
            recent = text.split(separator: "\n").suffix(Self.recentChanges).compactMap { try? decoder.decode(ContextChange.self, from: Data($0.utf8)) }
        }
    }

    /// Writes the facts (atomically) and appends the changes to the log, which is trimmed to its last 5,000 lines past
    /// 10,000.
    private func save(appending changes: [ContextChange]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let snapshot = lock.withLock { facts.values.sorted { $0.id < $1.id } }
        do {
            // Messages and mail are in here: only the person can read it.
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try encoder.encode(snapshot).write(to: factsURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: factsURL.path)
            guard !changes.isEmpty else { return }
            let lines = changes.compactMap { try? String(data: encoder.encode($0), encoding: .utf8) }.joined(separator: "\n") + "\n"
            if let handle = try? FileHandle(forWritingTo: changesURL) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(lines.utf8))
            } else {
                try Data(lines.utf8).write(to: changesURL, options: .atomic)
            }
            if let text = try? String(contentsOf: changesURL, encoding: .utf8) {
                let all = text.split(separator: "\n")
                if all.count > 10_000 { try all.suffix(5_000).joined(separator: "\n").appending("\n").write(to: changesURL, atomically: true, encoding: .utf8) }
            }
        } catch {
            // The next reconcile writes again.
        }
    }
}

/// Dates as the context reads them.
public enum ContextDates {
    /// A local ISO 8601 time, or a day (yyyy-MM-dd) read as local midnight.
    public static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
        if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: text)
    }

    /// "just now", "4 min ago", "3 h ago", "2 days ago".
    public static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "just now"
        case ..<3600: return "\(Int(seconds / 60)) min ago"
        case ..<172_800: return "\(Int(seconds / 3600)) h ago"
        default: return "\(Int(seconds / 86_400)) days ago"
        }
    }

    /// "Fri 4 Dec 14:30", as a person reads it.
    static func describe(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = .current
        formatter.dateFormat = "EEE d MMM HH:mm"
        return formatter.string(from: date)
    }
}
