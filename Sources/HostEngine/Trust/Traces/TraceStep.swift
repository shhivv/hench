import Foundation
import HostKit

/// The parts of a snapshot a model needs to learn from, without the whole tree.
public struct SnapshotSummary: Codable, Hashable, Sendable {
    /// The focused element, without its value.
    public struct Focus: Codable, Hashable, Sendable {
        public var id: String
        public var role: String
        public var name: String
    }

    public var app: String
    public var bundleID: String?
    public var window: String
    public var revision: String
    public var elementCount: Int
    public var focused: Focus?

    public init(_ snapshot: Snapshot) {
        app = snapshot.application
        bundleID = snapshot.bundleID
        window = snapshot.window
        revision = snapshot.revision
        elementCount = snapshot.elements.count
        focused = snapshot.elements.first(where: \.focused).map { Focus(id: $0.id, role: $0.role, name: $0.name) }
    }

    enum CodingKeys: String, CodingKey {
        case app, window, revision, focused
        case bundleID = "bundle_id", elementCount = "element_count"
    }
}

/// How a window changed across one step, by element id and semantic guard.
public struct DiffSummary: Codable, Hashable, Sendable {
    public var added: Int
    public var removed: Int
    public var changed: Int
    public var revisionChanged: Bool

    public init(added: Int, removed: Int, changed: Int, revisionChanged: Bool) {
        self.added = added; self.removed = removed; self.changed = changed; self.revisionChanged = revisionChanged
    }

    public init(before: Snapshot, after: Snapshot) {
        let old = Dictionary(before.elements.map { ($0.id, $0.semanticGuard) }, uniquingKeysWith: { a, _ in a })
        let new = Dictionary(after.elements.map { ($0.id, $0.semanticGuard) }, uniquingKeysWith: { a, _ in a })
        added = new.keys.filter { old[$0] == nil }.count
        removed = old.keys.filter { new[$0] == nil }.count
        changed = new.filter { id, guardHash in old[id].map { $0 != guardHash } ?? false }.count
        revisionChanged = before.revision != after.revision
    }

    enum CodingKeys: String, CodingKey {
        case added, removed, changed
        case revisionChanged = "revision_changed"
    }
}

/// One step of a run, as a training example for the future on-device model.
public struct TraceStep: Codable, Hashable, Sendable {
    public var taskID: String
    public var index: Int
    public var atMs: Int64
    /// What this step was trying to do, in the planner's words.
    public var subStep: String?
    public var snapshot: SnapshotSummary?
    /// The elements the host considered (compact form), best first.
    public var candidates: [JSONValue]
    /// The operation and its arguments.
    public var action: JSONValue
    public var channel: ChannelUse?
    public var diff: DiffSummary?
    /// done, changed, stale, refused, failed, skipped.
    public var outcome: String
    public var errorCode: String?

    public init(taskID: String, index: Int, atMs: Int64 = HostClock.epochMs(), subStep: String? = nil, snapshot: SnapshotSummary? = nil,
                candidates: [JSONValue] = [], action: JSONValue, channel: ChannelUse? = nil, diff: DiffSummary? = nil,
                outcome: String, errorCode: String? = nil) {
        self.taskID = taskID; self.index = index; self.atMs = atMs; self.subStep = subStep; self.snapshot = snapshot
        self.candidates = candidates; self.action = action; self.channel = channel; self.diff = diff
        self.outcome = outcome; self.errorCode = errorCode
    }

    enum CodingKeys: String, CodingKey {
        case index, snapshot, candidates, action, channel, diff, outcome
        case taskID = "task_id", atMs = "at_ms", subStep = "sub_step", errorCode = "error_code"
    }
}
