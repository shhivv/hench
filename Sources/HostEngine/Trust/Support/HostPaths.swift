import AppKit
import Foundation

/// Where the host keeps its state. Every store also takes an explicit root, so tests never touch these.
public enum HostPaths {
    /// ~/Library/Application Support/Hench, shared with the app.
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Hench", isDirectory: true)
    }

    /// ~/Library/Logs/Hench, where the app writes its log.
    public static var logsDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/Hench", isDirectory: true)
    }

    /// The name the app had before Hench, under which earlier versions kept their state and their log.
    static let earlierName = "Aero"

    /// Moves what earlier versions kept under the app's earlier name to Hench's, once, so the conversation, paired
    /// phones, ledgers and settings carry over: the state in Application Support, with Claude Code's transcripts of the
    /// planner's sessions (kept under a name made from the planner's folder, which moves with it, so the conversation
    /// still resumes), and the log. Call it first thing, before anything opens a file there. Each moves only when the
    /// old one exists and the new one doesn't, and nothing moves while another copy of the app runs (the next launch
    /// moves it). Returns what it moved.
    @discardableResult
    public static func adoptEarlierName(support: URL = supportDirectory, logs: URL = logsDirectory,
                                        claudeHome: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude", isDirectory: true),
                                        fileManager: FileManager = .default,
                                        otherCopyRunning: () -> Bool = otherCopyRunning) -> [String] {
        let earlierSupport = support.deletingLastPathComponent().appendingPathComponent(earlierName, isDirectory: true)
        let earlierLogs = logs.deletingLastPathComponent().appendingPathComponent(earlierName, isDirectory: true)
        func due(_ from: URL, _ to: URL) -> Bool { fileManager.fileExists(atPath: from.path) && !fileManager.fileExists(atPath: to.path) }
        guard due(earlierSupport, support) || due(earlierLogs, logs), !otherCopyRunning() else { return [] }
        var moved: [String] = []
        if due(earlierSupport, support), (try? fileManager.moveItem(at: earlierSupport, to: support)) != nil {
            moved.append(support.path)
            let planner = "Link/planner"
            let from = claudeTranscripts(of: earlierSupport.appendingPathComponent(planner, isDirectory: true), claudeHome: claudeHome)
            let to = claudeTranscripts(of: support.appendingPathComponent(planner, isDirectory: true), claudeHome: claudeHome)
            if due(from, to), (try? fileManager.moveItem(at: from, to: to)) != nil { moved.append(to.path) }
        }
        if due(earlierLogs, logs), (try? fileManager.moveItem(at: earlierLogs, to: logs)) != nil {
            try? fileManager.moveItem(at: logs.appendingPathComponent(earlierName.lowercased() + ".log"),
                                      to: logs.appendingPathComponent("hench.log"))
            moved.append(logs.path)
        }
        return moved
    }

    /// Whether another copy of the app runs: one whose state must not move from under it.
    public static func otherCopyRunning() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == HostConfig.domain && $0.processIdentifier != me }
    }

    /// Where Claude Code keeps the transcripts of the sessions it ran in `directory`: under `~/.claude/projects/`, in a
    /// folder named after the directory's path with every character but a letter or digit made `-`
    /// (`/Users/a/Library/Application Support/Hench/Link/planner` → `-Users-a-Library-Application-Support-Hench-Link-planner`).
    public static func claudeTranscripts(of directory: URL,
                                         claudeHome: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude", isDirectory: true)) -> URL {
        let name = String(directory.standardizedFileURL.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return claudeHome.appendingPathComponent("projects", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    /// Copy the settings the user kept under an earlier bundle ID to the current one, once: only when Hench has none of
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

    /// Settings of directions Hench dropped: the ChatGPT and Codex planners, the bundled arc-cua driver,
    /// grounding and the ultrafast loop, and the Composio key. Nothing reads them now.
    public static let retiredPreferences = ["ArcDriver", "ArcPackage", "ArcSettle", "ChatGPTClientID", "ChatGPTHostID",
                                            "CodexEffort", "CodexModel", "ComposioKeyRemoved", "DebugGrounding", "Ultrafast"]

    /// Deletes the retired settings from Hench's own domain, where `adoptLegacyPreferences` may have copied them. The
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
