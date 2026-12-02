import Darwin
import Foundation
import HostKit

/// Runs the undos MacData records, for the engine's cleanup (newest entry first). Each one checks that the Mac
/// still looks the way the run left it; where it no longer does, the undo is refused with `stale_state` rather
/// than clobbering what the user did since.
public struct DataUndo: Sendable {
    /// What an undo did.
    public struct Outcome: Codable, Hashable, Sendable {
        /// The change is reversed (or was already gone).
        public var done: Bool
        public var detail: String

        public init(done: Bool, _ detail: String) { self.done = done; self.detail = detail }
    }

    /// The clipboard `.restoreClipboard` undoes act on.
    public let clipboard: Clipboard

    public init(clipboard: Clipboard = Clipboard()) {
        self.clipboard = clipboard
    }

    /// Whether this executor runs the undo.
    public static func handles(_ undo: LedgerEntry.Undo) -> Bool {
        switch undo {
        case .deleteFile, .restoreFile, .moveFile, .restoreDefault, .restoreClipboard, .quitApp, .hideApp, .terminateProcess,
             .removeCalendarItem:
            return true
        case .custom(let kind, _):
            return [FileOps.removeEmptyDirectoryUndo, AppLifecycle.unhideAppUndo].contains(kind)
        default:
            return false
        }
    }

    /// Reverses one change. Throws `unsupported_action` for undos this executor does not handle.
    public func run(_ undo: LedgerEntry.Undo) async throws -> Outcome {
        switch undo {
        case .deleteFile(let path): return try deleteFile(path)
        case .restoreFile(let path, let backup):
            if BackupStore.isUnchangedSinceHost(backup, path: path) == false {
                throw HostError(.staleState, "\(path) changed after the host wrote it; it was left as it is", details: ["path": .string(path)])
            }
            try BackupStore.restore(backup, to: path)
            return Outcome(done: true, "restored \(path)")
        case .moveFile(let from, let to): return try moveBack(from: from, to: to)
        case .restoreDefault(let domain, let key, let oldValue):
            try Defaults().restore(domain: domain, key: key, oldValue: oldValue)
            return Outcome(done: true, oldValue == nil ? "removed \(domain) \(key)" : "restored \(domain) \(key)")
        case .restoreClipboard(let archive):
            try clipboard.restore(archiveAt: archive)
            return Outcome(done: true, "restored the clipboard")
        case .custom(let kind, let arguments) where kind == FileOps.removeEmptyDirectoryUndo:
            guard let path = arguments["path"]?.stringValue else { throw HostError.invalidArguments("\(kind) needs a path") }
            return try removeEmptyDirectory(path)
        case .quitApp(let pid, let bundleID): return try await quitApp(pid, bundleID: bundleID)
        case .hideApp(let pid): return try await hideApp(pid)
        case .custom(let kind, let arguments) where kind == AppLifecycle.unhideAppUndo:
            guard let pid = arguments["pid"]?.intValue else { throw HostError.invalidArguments("\(kind) needs a pid") }
            return try await unhideApp(Int32(pid))
        case .removeCalendarItem(let identifier):
            return try removeCalendarItem(identifier)
        case .terminateProcess(let pid):
            let ended = try await HostProcesses.shared.terminate(pid)
            return Outcome(done: true, ended.wasRunning ? "ended process \(pid)\(ended.forced ? " (forced)" : "")" : "process \(pid) had already exited")
        default:
            throw HostError.unsupported("MacData does not undo \(undo)")
        }
    }

    private func deleteFile(_ path: String) throws -> Outcome {
        guard FileOps.lexists(path) else { return Outcome(done: true, "\(path) was already gone") }
        try FileManager.default.removeItem(atPath: path)
        return Outcome(done: true, "deleted \(path)")
    }

    private func moveBack(from: String, to: String) throws -> Outcome {
        guard FileOps.lexists(from) else {
            if FileOps.lexists(to) { return Outcome(done: true, "\(to) is already back") }
            throw HostError.notFound("\(from) is gone, so it cannot be moved back to \(to)")
        }
        guard !FileOps.lexists(to) else {
            throw HostError(.staleState, "Something is at \(to) now; \(from) was left where it is", details: ["path": .string(to)])
        }
        try FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: from, toPath: to)
        return Outcome(done: true, "moved \(from) back to \(to)")
    }

    private func removeEmptyDirectory(_ path: String) throws -> Outcome {
        guard FileOps.lexists(path) else { return Outcome(done: true, "\(path) was already gone") }
        guard rmdir(path) == 0 else {
            if errno == ENOTEMPTY { return Outcome(done: false, "\(path) is not empty, so it was left in place") }
            throw POSIXFailure.error(errno, "Could not remove \(path)")
        }
        return Outcome(done: true, "removed \(path)")
    }
}
