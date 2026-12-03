import Foundation

/// iCloud in memory, for tests: a zone of records that sends when asked, logs every save and delete in order, and
/// lets a test play the phone (`phoneSaves`, `phoneDeletes`).
public actor MemoryCloudStore: CloudStore {
    public enum Operation: Hashable, Sendable {
        case save(CloudRecord)
        case delete(String)
    }

    /// What the zone holds now.
    public private(set) var records: [String: CloudRecord] = [:]
    /// Every save and delete that reached the zone, in order.
    public private(set) var log: [Operation] = []
    /// How many times `send` and `fetch` were called.
    public private(set) var sends = 0
    public private(set) var fetches = 0

    private var events: (@Sendable (CloudStoreEvent) async -> Void)?
    private var waitingSaves: [String: CloudRecord] = [:]
    private var waitingOrder: [String] = []
    private var waitingDeletes: [String] = []

    public init() {}

    public func start(_ events: @escaping @Sendable (CloudStoreEvent) async -> Void) async {
        self.events = events
    }

    public func stop() async {
        events = nil
    }

    public func save(_ records: [CloudRecord]) async {
        for record in records {
            waitingDeletes.removeAll { $0 == record.name }
            if waitingSaves.updateValue(record, forKey: record.name) == nil { waitingOrder.append(record.name) }
        }
    }

    public func delete(_ names: [String]) async {
        for name in names {
            if waitingSaves.removeValue(forKey: name) != nil { waitingOrder.removeAll { $0 == name } }
            if !waitingDeletes.contains(name) { waitingDeletes.append(name) }
        }
    }

    public func send() async {
        sends += 1
        let saved = waitingOrder.compactMap { waitingSaves[$0] }
        let deleted = waitingDeletes
        waitingSaves = [:]
        waitingOrder = []
        waitingDeletes = []
        guard !saved.isEmpty || !deleted.isEmpty else { return }
        for record in saved {
            records[record.name] = record
            log.append(.save(record))
        }
        for name in deleted {
            records[name] = nil
            log.append(.delete(name))
        }
        await events?(.sent(saved: saved, deleted: deleted))
    }

    public func fetch() async {
        fetches += 1
    }

    // MARK: The phone's side

    /// A phone saves records: they are in the zone, and the Mac is told as by a fetch.
    public func phoneSaves(_ saved: [CloudRecord]) async {
        for record in saved { records[record.name] = record }
        await events?(.fetched(saved: saved, deleted: []))
    }

    /// A phone deletes records.
    public func phoneDeletes(_ names: [String]) async {
        let deleted = names.compactMap { name in records.removeValue(forKey: name).map { (name: name, type: $0.type) } }
        await events?(.fetched(saved: [], deleted: deleted))
    }

    public private(set) var erased = 0

    public func eraseAll() async throws {
        records = [:]
        waitingSaves = [:]
        waitingOrder = []
        waitingDeletes = []
        erased += 1
    }

    /// iCloud forgets everything (another account, or the zone deleted).
    public func reset() async {
        records = [:]
        await events?(.reset)
    }

    /// The records of one type, by name.
    public func records(ofType type: String) -> [CloudRecord] {
        records.values.filter { $0.type == type }.sorted { $0.name < $1.name }
    }

    /// How many times a record by this name was saved.
    public func saveCount(_ name: String) -> Int {
        log.filter { if case .save(let record) = $0 { return record.name == name }; return false }.count
    }
}
