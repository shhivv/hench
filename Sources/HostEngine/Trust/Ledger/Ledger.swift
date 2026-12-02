import Foundation
import HostKit

/// One task's record of what it changed on the Mac. Every entry is appended to a JSONL file as it happens,
/// so a crash loses nothing: on the next launch `unfinished(root:)` finds ledgers whose cleanup never ran.
public final class Ledger: LedgerRecorder, @unchecked Sendable {
    public let taskID: String
    public let url: URL

    struct State {
        var entries: [LedgerEntry] = []
        /// The last undo result per entry id.
        var undone: [String: CleanupOutcome.Status] = [:]
        var finishedAtMs: Int64?
        var cleaning = false
    }

    let state: Locked<State>
    let log = HostLog.logger("engine")

    init(taskID: String, url: URL, state: State) {
        self.taskID = taskID
        self.url = url
        self.state = Locked(state)
    }

    /// ~/Library/Application Support/Third Hand/ledgers.
    public static var defaultRoot: URL { HostPaths.ledgers }

    /// Where a task's ledger lives under `root`.
    public static func url(for taskID: String, root: URL = defaultRoot) -> URL {
        root.appendingPathComponent(HostPaths.safeName(taskID) + ".jsonl")
    }

    /// Start the ledger for a task. A file left by an earlier run of the same task is reopened, never overwritten.
    public static func begin(taskID: String, root: URL = defaultRoot) throws -> Ledger {
        let url = url(for: taskID, root: root)
        if FileManager.default.fileExists(atPath: url.path) { return try open(url) }
        try JSONLinesFile.append(LedgerLine.begin(taskID), to: url)
        return Ledger(taskID: taskID, url: url, state: State())
    }

    /// Reopen a ledger file, as after a crash. An interrupted last line is dropped.
    public static func open(_ url: URL) throws -> Ledger {
        try JSONLinesFile.repairTail(url)
        var state = State()
        var taskID: String?
        for line in try JSONLinesFile.decode(LedgerLine.self, from: url) {
            switch line.type {
            case .begin:
                taskID = taskID ?? line.taskID
            case .entry:
                guard let entry = line.entry else { continue }
                state.entries.append(entry)
                // Anything recorded after a cleanup needs cleaning up again.
                state.finishedAtMs = nil
            case .undo:
                if let id = line.entryID, let status = line.status { state.undone[id] = status }
            case .finished:
                state.finishedAtMs = line.atMs
            }
        }
        return Ledger(taskID: taskID ?? url.deletingPathExtension().lastPathComponent, url: url, state: state)
    }

    /// Ledgers under `root` whose cleanup never finished, oldest first: the host stopped while they ran.
    public static func unfinished(root: URL = defaultRoot) -> [Ledger] {
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.pathExtension == "jsonl" }
            .sorted { modified($0) < modified($1) }
            .compactMap { url in
                do { return try open(url) } catch {
                    HostLog.logger("engine").error("Cannot read ledger \(url.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
                    return nil
                }
            }
            .filter { !$0.isFinished }
    }

    /// Delete a task's ledger file (records past their time to live).
    public static func remove(taskID: String, root: URL = defaultRoot) {
        try? FileManager.default.removeItem(at: url(for: taskID, root: root))
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    // MARK: Recording

    /// Record a change. Written to disk before returning; a failed write is logged and the entry kept in memory.
    public func record(_ entry: LedgerEntry) {
        var entry = entry
        if entry.taskID == nil { entry.taskID = taskID }
        state.withLock { state in
            state.entries.append(entry)
            state.finishedAtMs = nil
            write(.entry(entry))
        }
    }

    /// Record the user's focus and clipboard at the start, so cleanup puts them back in every mode.
    /// `clipboardArchive` is wherever the data module saved the clipboard.
    public func recordStartState(focusPID: Int32?, focusWindowID: UInt32? = nil, clipboardArchive: String?) {
        if let pid = focusPID {
            var subject: [String: JSONValue] = ["start_state": true, "pid": .number(Double(pid))]
            if let focusWindowID { subject["window_id"] = .number(Double(focusWindowID)) }
            record(LedgerEntry(kind: .focusChanged, subject: subject, undo: .restoreFocus(pid: pid, windowID: focusWindowID), cleanupByDefault: true))
        }
        if let clipboardArchive {
            record(LedgerEntry(kind: .clipboardChanged, subject: ["start_state": true],
                               undo: .restoreClipboard(archive: clipboardArchive), cleanupByDefault: true))
        }
    }

    // MARK: Reading

    /// Every entry, oldest first.
    public var entries: [LedgerEntry] { state.withLock { $0.entries } }

    /// Whether cleanup ran to the end after the last entry.
    public var isFinished: Bool { state.withLock { $0.finishedAtMs != nil } }

    /// Ids of entries whose undo succeeded.
    public var undoneEntryIDs: Set<String> {
        state.withLock { Set($0.undone.filter { $0.value == .done }.keys) }
    }

    /// Reversible entries not yet undone, newest first: what the host can still offer to undo.
    public var undoable: [LedgerEntry] {
        state.withLock { state in
            state.entries.reversed().filter { $0.reversible && state.undone[$0.id] != .done }
        }
    }

    // MARK: Writing

    /// Append a line. Callers hold the state lock, so the file's order is the memory order.
    func write(_ line: LedgerLine) {
        do { try JSONLinesFile.append(line, to: url) } catch {
            log.error("Ledger \(self.taskID, privacy: .public) could not be written: \(String(describing: error), privacy: .public)")
        }
    }
}
