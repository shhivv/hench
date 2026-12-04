import Foundation

/// Hench's memory and files: plain files on the Mac, in a folder the user can open (`~/Hench`). Being plain files, they
/// outlive any one planner: a different harness, or a local model, reads the same folder.
public struct AeroHome: Sendable {
    public let root: URL

    public init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Hench", isDirectory: true)) {
        self.root = root
    }

    /// The folder's name before the app was called Hench. `moveFromOldName` carries it over once.
    public static let oldName = "Aero"

    /// Renames the folder an earlier version made (`~/Aero`) to this one, when this one doesn't exist yet, so what the
    /// app remembers and the files it saved carry over. Does nothing when there is nothing to move, or when both exist.
    @discardableResult
    public static func moveFromOldName(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                       fileManager: FileManager = .default) -> Bool {
        let old = home.appendingPathComponent(oldName, isDirectory: true)
        let new = AeroHome(root: home.appendingPathComponent("Hench", isDirectory: true)).root
        guard fileManager.fileExists(atPath: old.path), !fileManager.fileExists(atPath: new.path) else { return false }
        return (try? fileManager.moveItem(at: old, to: new)) != nil
    }

    public var memory: URL { root.appendingPathComponent("memory", isDirectory: true) }
    public var files: URL { root.appendingPathComponent("files", isDirectory: true) }
    /// The photos they send Hench from their phone.
    /// What Hench has seen on the Mac (`ContextStore`).
    public var context: URL { root.appendingPathComponent("context", isDirectory: true) }
    public var photos: URL { root.appendingPathComponent("photos", isDirectory: true) }
    public var index: URL { memory.appendingPathComponent("MEMORY.md") }
    public var me: URL { memory.appendingPathComponent("me.md") }

    /// Makes the folder the first time, with a README, the memory index and a first note about the user. Never
    /// overwrites what is there.
    public func prepare(userName: String = NSFullUserName()) {
        let manager = FileManager.default
        try? manager.createDirectory(at: memory, withIntermediateDirectories: true)
        try? manager.createDirectory(at: files, withIntermediateDirectories: true)
        write(root.appendingPathComponent("README.md"), """
        # Hench

        This folder is Hench's memory and the files it keeps for you. Everything here stays on this Mac.

        - `memory/`: what Hench knows about you, the people in your life, how you like things done and what's going on.
          `MEMORY.md` lists the files. Read them, fix them, delete what you don't want remembered.
        - `files/`: things Hench saved for you.
        - `context/`: what Hench reads from your Mac (calendar, reminders, contacts, files you've opened) and keeps
          current, so it knows what's going on. It's rebuilt from your Mac: deleting it loses nothing.

        """)
        write(index, """
        # Memory

        - [me.md](me.md): who I am acting as: name, work, people, how they write, what they like

        """)
        let name = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        write(me, """
        # Me

        - Name: \(name.isEmpty ? "(not known yet)" : name)

        """)
    }

    private func write(_ url: URL, _ text: String) {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// What goes in every task's instructions: the memory index and the note about the user, each cut to a size
    /// that leaves room for the conversation.
    public func briefing(maxIndex: Int = 6000, maxMe: Int = 12000) -> String {
        let index = Self.read(index, limit: maxIndex)
        let me = Self.read(me, limit: maxMe)
        return """
        \(root.path)/memory/MEMORY.md:
        \(index.isEmpty ? "(empty)" : index)

        \(root.path)/memory/me.md:
        \(me.isEmpty ? "(empty)" : me)
        """
    }

    static func read(_ url: URL, limit: Int) -> String {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? String(trimmed.prefix(limit)) + "\n…(cut; read the file for the rest)" : trimmed
    }
}
