import Darwin
import Foundation
import HostKit

extension FileOps {
    /// Describes the item at a path (a symlink itself, with its target). A missing path is `exists: false`.
    public func stat(_ path: String) throws -> FileStat {
        let target = try protectedPaths.check(path, .read, followFinal: false)
        guard FileOps.lexists(target),
              let attributes = try? FileManager.default.attributesOfItem(atPath: target) else {
            return FileStat(path: target, exists: false)
        }
        let type = FileOps.type(of: target)
        return FileStat(
            path: target, exists: true, type: type,
            size: (attributes[.size] as? NSNumber)?.intValue,
            created: (attributes[.creationDate] as? Date).map(ISOTime.string),
            modified: (attributes[.modificationDate] as? Date).map(ISOTime.string),
            permissions: (attributes[.posixPermissions] as? NSNumber).map { String(format: "%04o", $0.intValue) },
            owner: attributes[.ownerAccountName] as? String,
            readable: access(target, R_OK) == 0,
            writable: access(target, W_OK) == 0,
            symlinkTarget: type == "symlink" ? try? FileManager.default.destinationOfSymbolicLink(atPath: target) : nil
        )
    }

    /// Lists a directory, optionally recursively, up to `limit` entries. Protected folders inside it are
    /// left out and not entered.
    public func list(_ path: String, recursive: Bool = false, includeHidden: Bool = false, limit: Int = 1000) throws -> FileListing {
        guard limit > 0 else { throw HostError.invalidArguments("limit must be positive") }
        let target = try protectedPaths.check(path, .read)
        guard FileOps.isDirectory(target) else {
            throw FileOps.lexists(target) ? HostError.invalidArguments("\(path) is not a directory") : HostError.notFound("No folder at \(path)")
        }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }
        if !includeHidden { options.insert(.skipsHiddenFiles) }
        // Unreadable folders (privacy-protected ones the host has no access to) are skipped, not fatal.
        guard let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: target, isDirectory: true), includingPropertiesForKeys: keys, options: options, errorHandler: { _, _ in true }
        ) else { throw HostError.permission("Cannot list \(path)") }

        var entries: [FileEntry] = []
        var truncated = false
        while let url = enumerator.nextObject() as? URL {
            if !protectedPaths.allows(url.path, .read, followFinal: false) {
                enumerator.skipDescendants()
                continue
            }
            if entries.count == limit { truncated = true; break }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let type = values?.isSymbolicLink == true ? "symlink" : values?.isDirectory == true ? "directory"
                : values?.isRegularFile == true ? "file" : "other"
            entries.append(FileEntry(
                name: url.lastPathComponent, path: url.path, type: type, size: type == "file" ? values?.fileSize : nil,
                modified: values?.contentModificationDate.map(ISOTime.string)
            ))
        }
        return FileListing(path: target, entries: entries, truncated: truncated)
    }
}
