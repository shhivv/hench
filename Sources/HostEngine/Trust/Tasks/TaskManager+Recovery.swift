import Foundation
import HostKit

/// Crash recovery, later undo and record expiry.
extension TaskManager {
    /// Clean up ledgers a crash left unfinished. Call once at launch, after undo executors are registered.
    @discardableResult
    public func recoverUnfinishedLedgers() async -> [String: [CleanupOutcome]] {
        var recovered: [String: [CleanupOutcome]] = [:]
        for ledger in Ledger.unfinished(root: env.ledgerRoot) where !active.contains(ledger.taskID) {
            let mode = records[ledger.taskID]?.spec.cleanup ?? .restore
            let outcomes = await ledger.runCleanup(mode: mode, registry: env.undo, entryTimeout: env.cleanupEntryTimeout)
            recovered[ledger.taskID] = outcomes
            if records[ledger.taskID] != nil {
                records[ledger.taskID]?.ledger = ledger.entries
                records[ledger.taskID]?.cleanup = outcomes
                save(ledger.taskID)
            }
            let failed = outcomes.filter { $0.status == .failed }.count
            audit(ledger.taskID, op: "cleanup_recovered", status: failed == 0 ? "done" : "partial",
                  detail: ["entries": .number(Double(outcomes.count)), "failed": .number(Double(failed))])
        }
        return recovered
    }

    /// Undo changes a finished task kept (the offer to undo in its report).
    public func undo(_ id: String, entryIDs: Set<String>) async throws -> TaskReport {
        let record = try record(id)
        guard record.status.isTerminal else { throw HostError(.staleState, "Undo is offered once the task has finished") }
        let url = Ledger.url(for: id, root: env.ledgerRoot)
        guard FileManager.default.fileExists(atPath: url.path) else { throw HostError.notFound("Task \(id) has no ledger") }
        let outcomes = await (try Ledger.open(url)).undo(entryIDs: entryIDs, registry: env.undo, entryTimeout: env.cleanupEntryTimeout)
        records[id]?.cleanup.append(contentsOf: outcomes)
        save(id)
        audit(id, op: "task_undo", status: outcomes.allSatisfy { $0.status != .failed } ? "done" : "partial",
              detail: ["entries": .array(outcomes.map { .string($0.entryID) })])
        return try get(id)
    }

    /// Forget finished tasks older than the record TTL, with their finished ledgers.
    public func purgeExpired(now: Int64 = HostClock.epochMs()) {
        let cutoff = now - Int64(env.recordTTL * 1000)
        for (id, record) in records where record.status.isTerminal && record.updatedAtMs < cutoff {
            records[id] = nil
            store.remove(id)
            let ledgerURL = Ledger.url(for: id, root: env.ledgerRoot)
            // An unfinished ledger is kept: recovery still has to clean up after it.
            if let ledger = try? Ledger.open(ledgerURL), ledger.isFinished { Ledger.remove(taskID: id, root: env.ledgerRoot) }
        }
    }
}
