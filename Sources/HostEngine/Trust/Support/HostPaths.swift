import AppKit
import Foundation

/// Where the host keeps its state. Every store also takes an explicit root, so tests never touch these.
public enum HostPaths {
    /// ~/Library/Application Support/Aero, shared with the app.
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Aero", isDirectory: true)
    }

    /// Move the state the app kept under its old name (`Third Hand`) to `Aero`, once, so ledgers, backups, the audit
    /// chain, settings and chat threads carry over. Call it first thing in every process, before anything opens a
    /// file there. Does nothing when `Aero` already exists, or while a copy still running under the old name uses it
    /// (the next launch moves it); a failed move leaves the old directory where it was.
    @discardableResult
    public static func adoptLegacyDirectory(in support: URL = supportDirectory, fileManager: FileManager = .default,
                                            oldCopyRunning: () -> Bool = legacyAppRunning) -> Bool {
        let legacy = support.deletingLastPathComponent().appendingPathComponent("Third Hand", isDirectory: true)
        guard fileManager.fileExists(atPath: legacy.path), !fileManager.fileExists(atPath: support.path), !oldCopyRunning() else { return false }
        do { try fileManager.moveItem(at: legacy, to: support) } catch { return false }
        // The old socket directory is dead: the host now listens under SDK/.
        try? fileManager.removeItem(at: support.appendingPathComponent("Host", isDirectory: true))
        return true
    }

    /// Whether a copy of the app built before the rename is running.
    public static func legacyAppRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == HostConfig.thirdHandDomain || $0.executableURL?.lastPathComponent == "ThirdHand"
        }
    }

    /// Copy the settings the user kept under an earlier bundle ID to the current one, once: only when Aero has none of
    /// its own, and from the newest earlier domain that has any. The old domains are left as they were. Settings
    /// administrators force through MDM are not copied: their profiles have to name the new domain.
    @discardableResult
    public static func adoptLegacyPreferences(from legacies: [String] = HostConfig.legacyDomains,
                                              to current: String = HostConfig.domain) -> Int {
        let user = kCFPreferencesCurrentUser, host = kCFPreferencesAnyHost
        guard (CFPreferencesCopyKeyList(current as CFString, user, host) as? [String] ?? []).isEmpty else { return 0 }
        for legacy in legacies {
            guard let keys = CFPreferencesCopyKeyList(legacy as CFString, user, host) as? [String], !keys.isEmpty,
                  let values = CFPreferencesCopyMultiple(keys as CFArray, legacy as CFString, user, host) as? [String: Any]
            else { continue }
            CFPreferencesSetMultiple(values as CFDictionary, nil, current as CFString, user, host)
            CFPreferencesSynchronize(current as CFString, user, host)
            return values.count
        }
        return 0
    }

    /// Settings of directions Aero dropped: the relay, the ChatGPT and Codex planners, the bundled arc-cua driver,
    /// grounding and the ultrafast loop, and the Composio key. Nothing reads them now.
    public static let retiredPreferences = ["AeroRelayURL", "ArcDriver", "ArcPackage", "ArcSettle", "ChatGPTClientID", "ChatGPTHostID",
                                            "CodexEffort", "CodexModel", "ComposioKeyRemoved", "DebugGrounding", "Ultrafast"]

    /// Deletes the retired settings from Aero's own domain, where `adoptLegacyPreferences` may have copied them. The
    /// earlier bundle IDs' domains are left as they were. Returns how many it deleted.
    @discardableResult
    public static func forgetRetiredPreferences(_ keys: [String] = retiredPreferences, in domain: String = HostConfig.domain) -> Int {
        let user = kCFPreferencesCurrentUser, host = kCFPreferencesAnyHost
        let present = Set(CFPreferencesCopyKeyList(domain as CFString, user, host) as? [String] ?? [])
        let retired = keys.filter(present.contains)
        guard !retired.isEmpty else { return 0 }
        CFPreferencesSetMultiple(nil, retired as CFArray, domain as CFString, user, host)
        CFPreferencesSynchronize(domain as CFString, user, host)
        return retired.count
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
