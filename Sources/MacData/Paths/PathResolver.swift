import Darwin
import Foundation
import HostKit

/// Turns paths from callers into the real locations they name, so a policy check sees through symlinks,
/// `..`, `~` and the Data-volume firmlink.
public enum PathResolver {
    /// The user's home directory from the account database, not `$HOME`, which a caller could change.
    public static var home: String {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    /// An absolute path from caller input: `~` expands to the home directory; relative paths are refused.
    public static func absolute(_ path: String) throws -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw HostError.invalidArguments("path must not be empty") }
        guard !trimmed.contains("\0") else { throw HostError.invalidArguments("path must not contain NUL") }
        if trimmed == "~" { return home }
        if trimmed.hasPrefix("~/") { return home + String(trimmed.dropFirst(1)) }
        guard trimmed.hasPrefix("/") else { throw HostError.invalidArguments("path must be absolute or start with ~/: \(path)") }
        return trimmed
    }

    /// The real location of an absolute path. Every existing symlink along the way is followed (the last
    /// component only when `followFinal`), including dangling ones, because writing through a dangling link
    /// creates its target. Components that do not exist yet are kept as written.
    public static func canonical(_ path: String, followFinal: Bool = true) -> String {
        var pending = components(path)
        var resolved: [String] = []
        var hops = 0
        while !pending.isEmpty {
            let part = pending.removeFirst()
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                if !resolved.isEmpty { resolved.removeLast() }
                continue
            }
            let candidate = "/" + (resolved + [part]).joined(separator: "/")
            if (followFinal || !pending.isEmpty), hops < 40, let target = symlinkTarget(candidate) {
                hops += 1
                if target.hasPrefix("/") { resolved = [] }
                pending = components(target) + pending
                continue
            }
            resolved.append(part)
        }
        return stripDataVolume("/" + resolved.joined(separator: "/"))
    }

    static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    static func symlinkTarget(_ path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK else { return nil }
        return try? FileManager.default.destinationOfSymbolicLink(atPath: path)
    }

    /// `/System/Volumes/Data/Users/…` is the same file as `/Users/…` (a firmlink); rules are written for the latter.
    static func stripDataVolume(_ path: String) -> String {
        let prefix = "/system/volumes/data"
        let lower = path.lowercased()
        if lower == prefix { return "/" }
        if lower.hasPrefix(prefix + "/") { return String(path.dropFirst(prefix.count)) }
        return path
    }
}
