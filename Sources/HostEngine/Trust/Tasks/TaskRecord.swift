import Foundation
import HostKit

/// A task as the manager keeps and persists it. Secret input values are never in it.
public struct TaskRecord: Codable, Sendable {
    public var id: String
    /// The spec with secret input values replaced by a placeholder.
    public var spec: TaskSpec
    public var caller: Caller
    public var status: TaskStatus
    public var history: [StatusChange]
    public var actions: [ActionLogEntry] = []
    public var checks: [CheckResult] = []
    public var ledger: [LedgerEntry] = []
    public var cleanup: [CleanupOutcome] = []
    public var question: TaskQuestion?
    public var approval: ApprovalRequest?
    public var result: JSONValue?
    public var error: HostError?

    init(id: String, spec: TaskSpec, caller: Caller, atMs: Int64 = HostClock.epochMs()) {
        self.id = id
        self.spec = TaskRecord.storable(spec)
        self.caller = caller
        self.status = .queued
        self.history = [StatusChange(.queued, atMs: atMs)]
    }

    public var createdAtMs: Int64 { history.first?.atMs ?? 0 }
    public var updatedAtMs: Int64 { history.last?.atMs ?? 0 }
    public var startedAtMs: Int64? { history.first { $0.status == .running }?.atMs }
    public var finishedAtMs: Int64? { status.isTerminal ? history.last?.atMs : nil }

    /// Move to `status`, timestamped. Throws `illegal_transition` for a move the state machine forbids.
    mutating func move(to status: TaskStatus, atMs: Int64 = HostClock.epochMs()) throws {
        try TaskStateMachine.check(from: self.status, to: status)
        self.status = status
        history.append(StatusChange(status, atMs: atMs))
    }

    /// The spec without secret values: what may be written to disk or shown.
    static func storable(_ spec: TaskSpec) -> TaskSpec {
        var copy = spec
        for name in spec.secretInputs where copy.inputs[name] != nil { copy.inputs[name] = .string(Redaction.placeholder) }
        return copy
    }

    var summary: TaskSummary {
        TaskSummary(taskID: id, status: status, goal: spec.goal, caller: caller.description, createdAtMs: createdAtMs, updatedAtMs: updatedAtMs)
    }
}

/// Task records on disk, one JSON file each, so `get_task` answers after a restart. Records expire after a TTL.
struct TaskStore: Sendable {
    let root: URL?

    private func url(_ id: String) -> URL? {
        root?.appendingPathComponent(HostPaths.safeName(id) + ".json")
    }

    /// Write a record, redacted with `secrets` as a last line of defence.
    func save(_ record: TaskRecord, secrets: [String]) {
        guard let url = url(record.id) else { return }
        do {
            try HostPaths.ensureDirectory(url.deletingLastPathComponent())
            let value = Redaction.redact(try JSONValue.encode(record), secrets: secrets)
            try Data(value.jsonString().utf8).write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            HostLog.logger("engine").error("Task \(record.id, privacy: .public) not saved: \(String(describing: error), privacy: .public)")
        }
    }

    func loadAll() -> [TaskRecord] {
        guard let root, let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
        return names.filter { $0.hasSuffix(".json") }.compactMap { name in
            let url = root.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let record = try? JSONDecoder().decode(TaskRecord.self, from: data) else {
                HostLog.logger("engine").error("Skipping unreadable task record \(name, privacy: .public)")
                return nil
            }
            return record
        }
    }

    func remove(_ id: String) {
        guard let url = url(id) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
