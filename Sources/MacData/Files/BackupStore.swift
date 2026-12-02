import CryptoKit
import Foundation
import HostKit

/// Copies of files the host is about to change, so a run can be undone. One store per task; the default
/// root is `~/Library/Application Support/Third Hand/backups/<task>/`. Copies are APFS clones where possible,
/// so backing up a large file is cheap.
public struct BackupStore: Sendable, Hashable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// Where every task's store lives by default.
    public static var defaultParent: URL {
        URL(fileURLWithPath: PathResolver.home)
            .appendingPathComponent("Library/Application Support/Third Hand/backups", isDirectory: true)
    }

    /// The default store for a task. The task id is reduced to a safe directory name.
    public static func standard(task: String) -> BackupStore {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        var name = String(task.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        if name.isEmpty || name.allSatisfy({ $0 == "." }) { name = "task" }
        return BackupStore(root: defaultParent.appendingPathComponent(String(name.prefix(100)), isDirectory: true))
    }

    /// Copies the item at a canonical path (file or directory) into the store and returns the copy's path.
    public func save(_ path: String) throws -> String {
        let fm = FileManager.default
        let slot = root.appendingPathComponent("\(HostClock.epochMs())-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try fm.createDirectory(at: slot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            let copy = slot.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
            try fm.copyItem(atPath: path, toPath: copy.path)
            return copy.path
        } catch {
            throw HostError(.commandFailed, "Could not back up \(path) before changing it: \(error.localizedDescription)")
        }
    }

    /// Puts a backup back at `path`, replacing whatever is there now. The copy is staged on the same volume
    /// first, so the final step replaces the item in one move.
    public static func restore(_ backup: String, to path: String) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backup) else { throw HostError.notFound("The backup \(backup) is gone") }
        let destination = URL(fileURLWithPath: path)
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".thirdhand-restore-\(UUID().uuidString)")
        do {
            try fm.copyItem(atPath: backup, toPath: staging.path)
            if FileOps.lexists(path) {
                _ = try fm.replaceItemAt(destination, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: destination)
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw HostError(.commandFailed, "Could not restore \(path) from its backup: \(error.localizedDescription)")
        }
    }

    /// Notes what the host left at the backed-up path, so an undo can tell whether someone changed it since.
    public static func noteResult(of backup: String, at path: String) {
        guard let digest = sha256(ofFile: path) else { return }
        try? Data(digest.utf8).write(to: resultNote(for: backup))
    }

    /// Whether the file at `path` is still what the host left there; nil when that is unknown.
    public static func isUnchangedSinceHost(_ backup: String, path: String) -> Bool? {
        guard let noted = try? String(contentsOf: resultNote(for: backup), encoding: .utf8) else { return nil }
        guard FileOps.lexists(path) else { return nil }
        return sha256(ofFile: path) == noted
    }

    static func resultNote(for backup: String) -> URL {
        URL(fileURLWithPath: backup).deletingLastPathComponent().appendingPathComponent(".host-result.sha256")
    }

    /// SHA-256 of a regular file, read in chunks; nil for anything else.
    static func sha256(ofFile path: String) -> String? {
        guard FileOps.type(of: path) == "file", let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Deletes the store and every backup in it, once the run's changes are final.
    public func removeAll() throws {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        try FileManager.default.removeItem(at: root)
    }
}
