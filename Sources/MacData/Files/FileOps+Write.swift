import Foundation
import HostKit

extension FileOps {
    /// Kind of the undo that removes a directory the run created, but only while it is empty: by then the
    /// user may have put something in it.
    public static let removeEmptyDirectoryUndo = "remove_empty_directory"

    /// Writes a file atomically. An existing file is backed up and replaced in one step (keeping its
    /// permissions and metadata); a new one is recorded as created.
    @discardableResult
    public func write(_ path: String, data: Data, createDirectories: Bool = false) throws -> FileChange {
        let target = try protectedPaths.check(path, .write)
        guard !FileOps.isDirectory(target) else { throw HostError.invalidArguments("\(path) is a directory") }
        let created = try ensureParent(of: target, create: createDirectories)
        do {
            if FileOps.lexists(target) {
                let backup = try backups.save(target)
                try replaceContents(of: target, with: data)
                BackupStore.noteResult(of: backup, at: target)
                record(.fileModified, ["path": .string(target), "backup": .string(backup), "bytes": .number(Double(data.count))],
                       undo: .restoreFile(path: target, backup: backup))
                return FileChange(change: "modified", path: target, backup: backup, bytes: data.count, createdDirectories: created)
            }
            try data.write(to: URL(fileURLWithPath: target), options: .atomic)
            record(.fileCreated, ["path": .string(target), "bytes": .number(Double(data.count))], undo: .deleteFile(path: target))
            return FileChange(change: "created", path: target, bytes: data.count, createdDirectories: created)
        } catch {
            throw FileOps.failure(error, "Could not write \(path)")
        }
    }

    /// Writes text as UTF-8.
    @discardableResult
    public func write(_ path: String, text: String, createDirectories: Bool = false) throws -> FileChange {
        try write(path, data: Data(text.utf8), createDirectories: createDirectories)
    }

    /// Appends to a file, backing it up first, or creates it.
    @discardableResult
    public func append(_ path: String, data: Data, createDirectories: Bool = false) throws -> FileChange {
        let target = try protectedPaths.check(path, .write)
        guard FileOps.lexists(target) else { return try write(path, data: data, createDirectories: createDirectories) }
        guard !FileOps.isDirectory(target) else { throw HostError.invalidArguments("\(path) is a directory") }
        do {
            let backup = try backups.save(target)
            guard let handle = FileHandle(forWritingAtPath: target) else { throw HostError.permission("Cannot write \(path)") }
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.synchronize()
            BackupStore.noteResult(of: backup, at: target)
            record(.fileModified, ["path": .string(target), "backup": .string(backup), "appended_bytes": .number(Double(data.count))],
                   undo: .restoreFile(path: target, backup: backup))
            return FileChange(change: "modified", path: target, backup: backup, bytes: data.count)
        } catch {
            throw FileOps.failure(error, "Could not append to \(path)")
        }
    }

    /// Appends UTF-8 text.
    @discardableResult
    public func append(_ path: String, text: String, createDirectories: Bool = false) throws -> FileChange {
        try append(path, data: Data(text.utf8), createDirectories: createDirectories)
    }

    /// Creates a directory (and, with `intermediates`, any missing parents). Each new directory is recorded
    /// with an undo that removes it only while empty.
    @discardableResult
    public func createDirectory(_ path: String, intermediates: Bool = true) throws -> FileChange {
        let target = try protectedPaths.check(path, .write)
        if FileOps.isDirectory(target) { return FileChange(change: "unchanged", path: target) }
        guard !FileOps.lexists(target) else { throw HostError.invalidArguments("\(path) exists and is not a directory") }
        let parentsCreated = try ensureParent(of: target, create: intermediates)
        try makeDirectory(target)
        return FileChange(change: "directory_created", path: target, createdDirectories: parentsCreated + [target])
    }

    /// Makes sure the parent directory exists, creating missing levels outermost first when allowed.
    func ensureParent(of target: String, create: Bool) throws -> [String] {
        var missing: [String] = []
        var directory = (target as NSString).deletingLastPathComponent
        while !FileOps.lexists(directory) && directory != "/" {
            missing.insert(directory, at: 0)
            directory = (directory as NSString).deletingLastPathComponent
        }
        guard !missing.isEmpty else {
            guard FileOps.isDirectory(directory) || directory == "/" else { throw HostError.invalidArguments("\(directory) is not a directory") }
            return []
        }
        guard create else { throw HostError.notFound("The folder \(missing[0]) does not exist") }
        for path in missing { try makeDirectory(path) }
        return missing
    }

    private func makeDirectory(_ path: String) throws {
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        } catch {
            throw FileOps.failure(error, "Could not create the folder \(path)")
        }
        record(.directoryCreated, ["path": .string(path)],
               undo: .custom(kind: FileOps.removeEmptyDirectoryUndo, arguments: ["path": .string(path)]))
    }

    /// Writes new contents beside the file on the same volume, then swaps them in, so the file is never half
    /// written and keeps its permissions, metadata and identity.
    private func replaceContents(of target: String, with data: Data) throws {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: target)
        let scratch = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fm.removeItem(at: scratch) }
        let staged = scratch.appendingPathComponent(url.lastPathComponent)
        try data.write(to: staged)
        _ = try fm.replaceItemAt(url, withItemAt: staged)
    }
}
