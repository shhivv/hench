import Foundation

/// Where the host keeps its state. Every store also takes an explicit root, so tests never touch these.
public enum HostPaths {
    /// ~/Library/Application Support/Third Hand, shared with the app.
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Third Hand", isDirectory: true)
    }

    public static var ledgers: URL { supportDirectory.appendingPathComponent("ledgers", isDirectory: true) }
    public static var tasks: URL { supportDirectory.appendingPathComponent("tasks", isDirectory: true) }
    public static var traces: URL { supportDirectory.appendingPathComponent("traces", isDirectory: true) }
    public static var audit: URL { supportDirectory.appendingPathComponent("audit", isDirectory: true) }
    public static var userSettings: URL { supportDirectory.appendingPathComponent("host-settings.json") }

    /// A path with `~` expanded and `.`/`..` removed; relative paths are left relative.
    public static func expand(_ path: String) -> String {
        (NSString(string: path).expandingTildeInPath as NSString).standardizingPath
    }

    /// The path with symlinks in its existing prefix resolved (/tmp → /private/tmp), for containment checks.
    static func canonical(_ path: String) -> String {
        var url = URL(fileURLWithPath: expand(path))
        var missing: [String] = []
        // resolvingSymlinksInPath only resolves components that exist, so resolve the longest existing prefix.
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
            missing.insert(url.lastPathComponent, at: 0)
            url.deleteLastPathComponent()
        }
        var resolved = url.resolvingSymlinksInPath()
        for component in missing { resolved.appendPathComponent(component) }
        return resolved.standardizedFileURL.path
    }

    /// Whether `path` is `root` or inside it, after both are canonicalised.
    static func contains(root: String, path: String) -> Bool {
        let root = canonical(root), path = canonical(path)
        if root == "/" { return true }
        return path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// Create a private directory (0700) if it is missing.
    static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// A file name safe to put under a root, from an id the caller chose.
    static func safeName(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = String(id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return trimmed.isEmpty ? "_" : String(trimmed.prefix(120))
    }
}
