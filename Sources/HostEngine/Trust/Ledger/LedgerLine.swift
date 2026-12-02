import Foundation
import HostKit

/// One line of a ledger file. The file is a log, not a snapshot: entries, then the result of each undo,
/// then `finished`, so a crash anywhere leaves enough to finish cleanup on the next launch.
struct LedgerLine: Codable {
    enum Kind: String, Codable { case begin, entry, undo, finished }

    var type: Kind
    var atMs: Int64
    var taskID: String?
    var entry: LedgerEntry?
    var entryID: String?
    var status: CleanupOutcome.Status?
    var error: HostError?
    var mode: CleanupMode?

    enum CodingKeys: String, CodingKey {
        case type, entry, status, error, mode
        case atMs = "at_ms", taskID = "task_id", entryID = "entry_id"
    }

    static func begin(_ taskID: String) -> LedgerLine {
        LedgerLine(type: .begin, atMs: HostClock.epochMs(), taskID: taskID)
    }

    static func entry(_ entry: LedgerEntry) -> LedgerLine {
        LedgerLine(type: .entry, atMs: entry.atMs, entry: entry)
    }

    static func undo(_ outcome: CleanupOutcome) -> LedgerLine {
        LedgerLine(type: .undo, atMs: HostClock.epochMs(), entryID: outcome.entryID, status: outcome.status, error: outcome.error)
    }

    static func finished(_ mode: CleanupMode) -> LedgerLine {
        LedgerLine(type: .finished, atMs: HostClock.epochMs(), mode: mode)
    }
}
