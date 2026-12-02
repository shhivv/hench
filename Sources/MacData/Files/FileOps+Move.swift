import Foundation
import HostKit

extension FileOps {
    /// Moves or renames an item (a symlink itself, not what it points to). Replacing an existing destination
    /// needs `overwrite`, and the destination is backed up first.
    @discardableResult
    public func move(_ from: String, to: String, overwrite: Bool = false, createDirectories: Bool = false) throws -> FileChange {
        let source = try protectedPaths.check(from, .write, followFinal: false)
        let destination = try protectedPaths.check(to, .write, followFinal: false)
        _ = try existingType(source, original: from)
        guard source != destination else { return FileChange(change: "unchanged", path: destination) }
        let created = try ensureParent(of: destination, create: createDirectories)
        let backup = try clearDestination(destination, original: to, overwrite: overwrite)
        do {
            try FileManager.default.moveItem(atPath: source, toPath: destination)
        } catch {
            throw FileOps.failure(error, "Could not move \(from) to \(to)")
        }
        record(.fileMoved, ["from": .string(source), "to": .string(destination)], undo: .moveFile(from: destination, to: source))
        return FileChange(change: "moved", path: destination, from: source, backup: backup, createdDirectories: created)
    }

    /// Copies an item. A new destination is recorded as created; replacing one needs `overwrite` and backs it up.
    @discardableResult
    public func copy(_ from: String, to: String, overwrite: Bool = false, createDirectories: Bool = false) throws -> FileChange {
        let source = try protectedPaths.check(from, .read)
        let destination = try protectedPaths.check(to, .write, followFinal: false)
        _ = try existingType(source, original: from)
        guard source != destination else { throw HostError.invalidArguments("Cannot copy \(from) onto itself") }
        let created = try ensureParent(of: destination, create: createDirectories)
        let backup = try clearDestination(destination, original: to, overwrite: overwrite)
        do {
            try FileManager.default.copyItem(atPath: source, toPath: destination)
        } catch {
            throw FileOps.failure(error, "Could not copy \(from) to \(to)")
        }
        if backup == nil {
            record(.fileCreated, ["path": .string(destination), "copied_from": .string(source)], undo: .deleteFile(path: destination))
        }
        return FileChange(change: "copied", path: destination, from: source, backup: backup, createdDirectories: created)
    }

    /// Moves an item to the Trash. The undo moves it back out, from wherever the Trash put it.
    @discardableResult
    public func trash(_ path: String) throws -> FileChange {
        let target = try protectedPaths.check(path, .write, followFinal: false)
        _ = try existingType(target, original: path)
        var resulting: NSURL?
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: target), resultingItemURL: &resulting)
        } catch {
            throw FileOps.failure(error, "Could not move \(path) to the Trash")
        }
        let trashed = resulting?.path
        var subject: [String: JSONValue] = ["path": .string(target)]
        if let trashed { subject["trashed_to"] = .string(trashed) }
        record(.fileTrashed, subject, undo: trashed.map { .moveFile(from: $0, to: target) })
        return FileChange(change: "trashed", path: target, trashedTo: trashed)
    }

    /// Backs up and removes whatever is at a destination about to be replaced; records the restore.
    private func clearDestination(_ destination: String, original: String, overwrite: Bool) throws -> String? {
        guard FileOps.lexists(destination) else { return nil }
        guard overwrite else {
            throw HostError(.invalidArguments, "\(original) already exists; pass overwrite to replace it", details: ["path": .string(destination)])
        }
        let backup = try backups.save(destination)
        do {
            try FileManager.default.removeItem(atPath: destination)
        } catch {
            throw FileOps.failure(error, "Could not replace \(original)")
        }
        record(.fileModified, ["path": .string(destination), "backup": .string(backup), "replaced": true],
               undo: .restoreFile(path: destination, backup: backup))
        return backup
    }
}
