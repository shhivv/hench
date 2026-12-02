import Darwin
import Foundation
import HostKit

/// Files for the data tier. Every path is checked against `ProtectedPaths` after symlinks are resolved;
/// anything about to be modified or overwritten is copied into the `BackupStore` first, and every change is
/// recorded with its undo. Files a task was asked to write stay by default (`cleanupByDefault` is false).
public struct FileOps: Sendable {
    public let backups: BackupStore
    public let protectedPaths: ProtectedPaths
    public let ledger: LedgerRecorder?
    let shell: Shell

    /// File operations that back up into `backups` and report to `ledger`. The backups themselves become
    /// read-only to these operations.
    public init(backups: BackupStore, protectedPaths: ProtectedPaths = .standard, ledger: LedgerRecorder? = nil) {
        self.backups = backups
        self.protectedPaths = protectedPaths.adding(backups.root.path, .readOnly, reason: "the host's backups")
        self.ledger = ledger
        self.shell = Shell(protectedPaths: self.protectedPaths)
    }

    // MARK: Reading

    /// Reads a file as UTF-8 text, at most `limit` bytes of it.
    public func readText(_ path: String, limit: Int = 1 << 20) throws -> FileContents {
        var contents = try read(path, offset: 0, limit: limit)
        var bytes = contents.data ?? Data()
        // A cut in the middle of a character is not corruption; trim back to the last whole one.
        if contents.truncated, String(data: bytes, encoding: .utf8) == nil {
            for drop in 1...3 where bytes.count >= drop && String(data: bytes.dropLast(drop), encoding: .utf8) != nil {
                bytes = bytes.dropLast(drop)
                break
            }
        }
        let strict = String(data: bytes, encoding: .utf8)
        contents.text = strict ?? String(decoding: bytes, as: UTF8.self)
        contents.lossy = strict == nil
        contents.data = nil
        return contents
    }

    /// Reads up to `limit` raw bytes from `offset`.
    public func readData(_ path: String, offset: Int = 0, limit: Int = 1 << 20) throws -> FileContents {
        try read(path, offset: offset, limit: limit)
    }

    private func read(_ path: String, offset: Int, limit: Int) throws -> FileContents {
        guard offset >= 0, limit >= 0 else { throw HostError.invalidArguments("offset and limit must not be negative") }
        let target = try protectedPaths.check(path, .read)
        let kind = try existingType(target, original: path)
        guard kind != "directory" else { throw HostError.invalidArguments("\(path) is a directory; list it instead") }
        guard let handle = FileHandle(forReadingAtPath: target) else { throw HostError.permission("Cannot read \(path)") }
        defer { try? handle.close() }
        let size = Int((try? FileManager.default.attributesOfItem(atPath: target)[.size] as? NSNumber)?.intValue ?? 0)
        try handle.seek(toOffset: UInt64(offset))
        let data = try handle.read(upToCount: limit) ?? Data()
        return FileContents(path: target, text: nil, data: data, size: size, offset: offset,
                            truncated: offset + data.count < size, lossy: false)
    }

    // MARK: Shared helpers

    /// Whether anything (even a dangling symlink) is at the path.
    static func lexists(_ path: String) -> Bool {
        var info = Darwin.stat()
        return lstat(path, &info) == 0
    }

    static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    func existingType(_ canonical: String, original: String) throws -> String {
        guard FileOps.lexists(canonical) else { throw HostError.notFound("No file at \(original)") }
        return FileOps.type(of: canonical)
    }

    static func type(of path: String) -> String {
        var info = Darwin.stat()
        guard lstat(path, &info) == 0 else { return "missing" }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return "file"
        case S_IFDIR: return "directory"
        case S_IFLNK: return "symlink"
        default: return "other"
        }
    }

    func record(_ kind: LedgerEntry.Kind, _ subject: [String: JSONValue], undo: LedgerEntry.Undo?) {
        ledger?.record(LedgerEntry(kind: kind, subject: subject, undo: undo, cleanupByDefault: false))
    }

    static func failure(_ error: Error, _ what: String) -> HostError {
        if let error = error as? HostError { return error }
        return HostError(.commandFailed, "\(what): \(error.localizedDescription)")
    }
}
