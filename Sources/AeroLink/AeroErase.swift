import Foundation

/// "Erase everything": the part on this Mac. Aero's copy in iCloud goes first (`CloudSync.eraseAll`), so a failure
/// there leaves everything as it was. The running app then asks for the rest (`request`) and relaunches; the next
/// launch erases it (`finishIfRequested`) before anything opens a file, so nothing the last run still held, such as
/// work that was ending, can be written back.
public enum AeroErase {
    /// The request, beside Aero's state folder rather than in it, so erasing that folder can't lose it first.
    public static func marker(support: URL) -> URL {
        support.deletingLastPathComponent().appendingPathComponent("Aero.erase")
    }

    public static func request(support: URL) throws {
        try Data().write(to: marker(support: support))
    }

    /// Erases (`local`) when asked to by the last run, and then forgets the request. Returns whether it erased.
    @discardableResult
    public static func finishIfRequested(support: URL, home: URL, plannerDirectories: [URL], defaultsDomains: [String],
                                         keepingDefaults kept: Set<String> = [],
                                         claudeHome: URL = FileManager.default.homeDirectoryForCurrentUser
                                             .appendingPathComponent(".claude", isDirectory: true),
                                         fileManager: FileManager = .default) -> Bool {
        let marker = marker(support: support)
        guard fileManager.fileExists(atPath: marker.path) else { return false }
        local(support: support, home: home, plannerDirectories: plannerDirectories, defaultsDomains: defaultsDomains,
              keepingDefaults: kept, claudeHome: claudeHome, fileManager: fileManager)
        try? fileManager.removeItem(at: marker)
        return true
    }

    /// Where Claude Code keeps the transcripts of the sessions it ran in `directory`: under `~/.claude/projects/`, in a
    /// folder named after the directory's path with every character but a letter or digit made `-`
    /// (`/Users/a/Library/Application Support/Aero/Link/planner` → `-Users-a-Library-Application-Support-Aero-Link-planner`).
    public static func transcripts(of directory: URL,
                                   claudeHome: URL = FileManager.default.homeDirectoryForCurrentUser
                                       .appendingPathComponent(".claude", isDirectory: true)) -> URL {
        let name = String(directory.standardizedFileURL.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return claudeHome.appendingPathComponent("projects", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    /// Deletes Aero's state (`support`: the conversation, paired phones, sessions, history), its home (`home`: what it
    /// remembers about the person and the files it saved), the transcripts Claude Code kept of the planner's sessions
    /// run in `plannerDirectories`, and Aero's settings in `defaultsDomains` (the current bundle ID's and the earlier
    /// ones', which would otherwise be copied back on the next launch), but for the keys in `kept`: what Aero noted
    /// about macOS, which erasing doesn't change. Returns the paths it could not delete.
    @discardableResult
    public static func local(support: URL, home: URL, plannerDirectories: [URL], defaultsDomains: [String],
                             keepingDefaults kept: Set<String> = [],
                             claudeHome: URL = FileManager.default.homeDirectoryForCurrentUser
                                 .appendingPathComponent(".claude", isDirectory: true),
                             fileManager: FileManager = .default) -> [String] {
        var failed: [String] = []
        let folders = plannerDirectories.map { transcripts(of: $0, claudeHome: claudeHome) } + [support, home]
        for folder in folders where fileManager.fileExists(atPath: folder.path) {
            do { try fileManager.removeItem(at: folder) } catch { failed.append(folder.path) }
        }
        for domain in defaultsDomains {
            let user = kCFPreferencesCurrentUser, host = kCFPreferencesAnyHost
            let keys = (CFPreferencesCopyKeyList(domain as CFString, user, host) as? [String] ?? []).filter { !kept.contains($0) }
            guard !keys.isEmpty else { continue }
            CFPreferencesSetMultiple(nil, keys as CFArray, domain as CFString, user, host)
            CFPreferencesSynchronize(domain as CFString, user, host)
        }
        return failed
    }
}
