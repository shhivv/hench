import Foundation

// Hench Cloud (docs/hench-cloud.md): the iPhone and the Mac talk through records in Hench's zone of the person's own
// private iCloud database. These are the records as Hench sees them, and what it needs of CloudKit.

/// A plain field's value: visible to Apple, so only routing and ordering, never content.
public enum CloudField: Hashable, Sendable {
    case string(String)
    case int(Int64)
    case date(Date)

    public var string: String? { if case .string(let value) = self { return value }; return nil }
    public var int: Int64? { if case .int(let value) = self { return value }; return nil }
    public var date: Date? { if case .date(let value) = self { return value }; return nil }
}

/// One record of Hench's zone: its type, its name, its plain fields, its encrypted fields (CloudKit's
/// `encryptedValues`, always text here: JSON or a sentence) and its assets (a file each, encrypted by CloudKit).
public struct CloudRecord: Hashable, Sendable {
    public var type: String
    public var name: String
    public var plain: [String: CloudField]
    public var encrypted: [String: String]
    public var assets: [String: URL]

    public init(type: String, name: String, plain: [String: CloudField] = [:], encrypted: [String: String] = [:],
                assets: [String: URL] = [:]) {
        self.type = type; self.name = name; self.plain = plain; self.encrypted = encrypted; self.assets = assets
    }
}

/// The record types and their fields, as the contract's table gives them. CloudKit's store writes exactly these.
public enum CloudSchema {
    public static let containerID = "iCloud.com.getaero.app"
    public static let zoneName = "Aero"

    /// Plain fields, by record type.
    static let plain: [String: [String]] = [
        "Mac": ["seenAt"], "Thread": ["mac", "updatedAt"], "Event": ["mac", "thread", "seq"], "Command": ["mac", "device", "at"],
        "Reply": ["mac", "device"], "Frame": ["seq", "at"], "Alert": ["mac", "thread", "event"], "Device": ["seenAt"],
        "Action": ["mac", "device", "at"],
    ]
    /// Encrypted fields, by record type.
    static let encrypted: [String: [String]] = [
        "Mac": ["info"], "Thread": ["json"], "Event": ["json"], "Command": ["json"], "Reply": ["json"], "Frame": ["meta"],
        "Alert": ["title", "body"], "Device": ["info"], "Action": ["json"],
    ]
    /// Asset fields, by record type.
    static let assets: [String: [String]] = ["Frame": ["image"]]
}

/// What the store tells Hench Cloud.
public enum CloudStoreEvent: Sendable {
    /// Records other devices saved or deleted (deletions give the record's name and type).
    case fetched(saved: [CloudRecord], deleted: [(name: String, type: String)])
    /// Records this Mac saved or deleted that are now in iCloud.
    case sent(saved: [CloudRecord], deleted: [String])
    /// iCloud no longer has what this Mac wrote (the account changed, or the zone was deleted): mirror it all again.
    case reset
}

/// What Hench Cloud needs of CloudKit: save and delete records, send now, fetch now. The real store is
/// `CloudKitStore` (CKSyncEngine); tests use `MemoryCloudStore`.
public protocol CloudStore: AnyObject, Sendable {
    /// Starts syncing, telling `events` what happens, in order.
    func start(_ events: @escaping @Sendable (CloudStoreEvent) async -> Void) async
    func stop() async
    /// Saves these records (replacing any by the same name) at the next send.
    func save(_ records: [CloudRecord]) async
    /// Deletes the records by these names at the next send.
    func delete(_ names: [String]) async
    /// Sends what is waiting now, instead of when CloudKit would on its own.
    func send() async
    /// Fetches what other devices changed now (on a push, and every few seconds in case one was missed).
    func fetch() async
    /// Deletes Hench's zone, and so everything Hench keeps in this iCloud, and forgets what this store knew: the next
    /// `start` makes the zone again, empty. Phones drop their copy when they see the zone deleted. Called stopped.
    func eraseAll() async throws
}
