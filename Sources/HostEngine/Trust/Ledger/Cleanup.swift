import Foundation
import HostKit

/// What cleanup did with one ledger entry.
public struct CleanupOutcome: Codable, Hashable, Sendable {
    /// What happened to one entry.
    public enum Status: String, Codable, Sendable {
        /// The undo ran.
        case done
        /// The undo ran and failed, or no executor was registered for it.
        case failed
        /// Nothing to run: see `reason`.
        case skipped
        /// Reversible, but the cleanup mode leaves it in place; it can still be undone later.
        case kept
    }

    /// Why an entry was skipped or kept.
    public enum Reason: String, Codable, Sendable {
        case notReversible = "not_reversible"
        /// A later focus or clipboard restore; only the state at the start is put back.
        case superseded
        case alreadyUndone = "already_undone"
        case keptByMode = "kept_by_mode"
    }

    public var entryID: String
    public var kind: LedgerEntry.Kind
    public var undo: String?
    public var status: Status
    public var reason: Reason?
    public var error: HostError?
    public var elapsedMs: Double?

    public init(entryID: String, kind: LedgerEntry.Kind, undo: String?, status: Status, reason: Reason? = nil,
                error: HostError? = nil, elapsedMs: Double? = nil) {
        self.entryID = entryID; self.kind = kind; self.undo = undo; self.status = status; self.reason = reason
        self.error = error; self.elapsedMs = elapsedMs
    }

    enum CodingKeys: String, CodingKey {
        case kind, undo, status, reason, error
        case entryID = "entry_id", elapsedMs = "elapsed_ms"
    }
}

public extension Ledger {
    /// The entries cleanup undoes in `mode`, newest first. Focus and clipboard go back to their state at the
    /// start in every mode; `restore` also undoes `cleanupByDefault` entries; `undoAll` undoes everything reversible.
    func cleanupPlan(mode: CleanupMode) -> [LedgerEntry] {
        state.withLock { Ledger.plan(mode: mode, entries: $0.entries, undone: $0.undone) }
    }

    /// Undo the plan for `mode`, newest first, carrying on past failures, then mark the ledger finished.
    /// Returns one outcome per entry, newest first. Not cancellable: cleanup must finish after a cancel.
    func runCleanup(mode: CleanupMode, registry: UndoRegistry, entryTimeout: TimeInterval = 20) async -> [CleanupOutcome] {
        guard beginCleaning() else {
            log.notice("Cleanup of \(self.taskID, privacy: .public) is already running")
            return []
        }
        let (entries, undone) = state.withLock { ($0.entries, $0.undone) }
        let planned = Set(Ledger.plan(mode: mode, entries: entries, undone: undone).map(\.id))
        let firstRestores = Ledger.firstUserStateRestores(entries)
        var outcomes: [CleanupOutcome] = []
        for entry in entries.reversed() {
            if planned.contains(entry.id) {
                outcomes.append(await perform(entry, registry: registry, timeout: entryTimeout))
                continue
            }
            let reason: CleanupOutcome.Reason
            if entry.undo == nil { reason = .notReversible }
            else if undone[entry.id] == .done { reason = .alreadyUndone }
            else if entry.undo?.restoresUserState == true, !firstRestores.contains(entry.id) { reason = .superseded }
            else { reason = .keptByMode }
            let status: CleanupOutcome.Status = reason == .keptByMode ? .kept : .skipped
            outcomes.append(CleanupOutcome(entryID: entry.id, kind: entry.kind, undo: entry.undo?.key.rawValue, status: status, reason: reason))
        }
        state.withLock { state in
            state.finishedAtMs = HostClock.epochMs()
            state.cleaning = false
            write(.finished(mode))
        }
        return outcomes
    }

    /// Undo chosen entries later (the user accepted the offer to undo), newest first.
    /// Entries that are not reversible or already undone are skipped.
    func undo(entryIDs: Set<String>, registry: UndoRegistry, entryTimeout: TimeInterval = 20) async -> [CleanupOutcome] {
        guard beginCleaning() else { return [] }
        let (entries, undone) = state.withLock { ($0.entries, $0.undone) }
        var outcomes: [CleanupOutcome] = []
        for entry in entries.reversed() where entryIDs.contains(entry.id) {
            if entry.undo == nil {
                outcomes.append(CleanupOutcome(entryID: entry.id, kind: entry.kind, undo: nil, status: .skipped, reason: .notReversible))
            } else if undone[entry.id] == .done {
                outcomes.append(CleanupOutcome(entryID: entry.id, kind: entry.kind, undo: entry.undo?.key.rawValue, status: .skipped, reason: .alreadyUndone))
            } else {
                outcomes.append(await perform(entry, registry: registry, timeout: entryTimeout))
            }
        }
        state.withLock { $0.cleaning = false }
        return outcomes
    }

    // MARK: Internals

    private func beginCleaning() -> Bool {
        state.withLock { state in
            guard !state.cleaning else { return false }
            state.cleaning = true
            return true
        }
    }

    private func perform(_ entry: LedgerEntry, registry: UndoRegistry, timeout: TimeInterval) async -> CleanupOutcome {
        guard let undo = entry.undo else {
            return CleanupOutcome(entryID: entry.id, kind: entry.kind, undo: nil, status: .skipped, reason: .notReversible)
        }
        let start = HostClock.nowMs()
        var outcome = CleanupOutcome(entryID: entry.id, kind: entry.kind, undo: undo.key.rawValue, status: .done)
        if let executor = registry.executor(for: undo) {
            do {
                try await withDeadline(timeout, "Undo \(undo.key)") { try await executor.undo(undo, for: entry) }
            } catch {
                outcome.status = .failed
                outcome.error = HostError.from(error)
                log.error("Undo \(undo.key.rawValue, privacy: .public) of \(entry.id, privacy: .public) failed: \(outcome.error?.code.rawValue ?? "", privacy: .public)")
            }
        } else {
            outcome.status = .failed
            outcome.error = HostError(.noUndoExecutor, "No undo executor is registered for \(undo.key)")
        }
        outcome.elapsedMs = HostClock.elapsedMs(since: start)
        let recorded = outcome
        state.withLock { state in
            state.undone[entry.id] = recorded.status
            write(.undo(recorded))
        }
        return outcome
    }

    static func plan(mode: CleanupMode, entries: [LedgerEntry], undone: [String: CleanupOutcome.Status]) -> [LedgerEntry] {
        let firstRestores = firstUserStateRestores(entries)
        return entries.reversed().filter { entry in
            guard let undo = entry.undo, undone[entry.id] != .done else { return false }
            if undo.restoresUserState { return firstRestores.contains(entry.id) }
            if undo.putsBackHiddenWindow { return true }
            switch mode {
            case .restore: return entry.cleanupByDefault
            case .keep: return false
            case .undoAll: return true
            }
        }
    }

    /// The earliest focus restore and the earliest clipboard restore: the user's state before the run.
    static func firstUserStateRestores(_ entries: [LedgerEntry]) -> Set<String> {
        var seen: [UndoKey: String] = [:]
        for entry in entries {
            guard let undo = entry.undo, undo.restoresUserState, seen[undo.key] == nil else { continue }
            seen[undo.key] = entry.id
        }
        return Set(seen.values)
    }
}
