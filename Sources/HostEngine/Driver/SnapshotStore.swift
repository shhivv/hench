import Foundation
import HostKit

/// The snapshots callers act on, by name ("s1", "s2"…), the newest 64 kept: arc-cua's server keeps them the same way.
public final class SnapshotStore: @unchecked Sendable {
    public static let capacity = 64

    private let lock = NSLock()
    private var names: [String] = []
    private var snapshots: [String: Snapshot] = [:]
    private var next = 0

    public init() {}

    /// Keep a snapshot; returns its name.
    public func keep(_ snapshot: Snapshot) -> String {
        lock.withLock {
            next += 1
            let name = "s\(next)"
            snapshots[name] = snapshot
            names.append(name)
            while names.count > Self.capacity { snapshots[names.removeFirst()] = nil }
            return name
        }
    }

    /// The named snapshot; fails with `snapshot_expired` when it was never kept, was dropped, or its app released.
    public func snapshot(_ name: String) throws -> Snapshot {
        guard let snapshot = lock.withLock({ snapshots[name] }) else {
            throw HostError(.snapshotExpired, "Unknown or expired snapshot '\(name)'; observe again")
        }
        return snapshot
    }

    /// Forget an app's snapshots, or every snapshot when `pid` is nil.
    public func forget(pid: Int32?) {
        lock.withLock {
            let dropped = Set(names.filter { name in pid.map { snapshots[name]?.pid == $0 } ?? true })
            names.removeAll(where: dropped.contains)
            for name in dropped { snapshots[name] = nil }
        }
    }
}
