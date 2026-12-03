import Foundation

/// Aero's memory and files: plain files on the Mac, in a folder the user can open (`~/Aero`). Being plain files, they
/// outlive any one planner: a different harness, or a local model, reads the same folder.
public struct AeroHome: Sendable {
    public let root: URL

    public init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Aero", isDirectory: true)) {
        self.root = root
    }

    public var memory: URL { root.appendingPathComponent("memory", isDirectory: true) }
    public var files: URL { root.appendingPathComponent("files", isDirectory: true) }
    public var index: URL { memory.appendingPathComponent("MEMORY.md") }
    public var me: URL { memory.appendingPathComponent("me.md") }

    /// Makes the folder the first time, with a README, the memory index and a first note about the user. Never
    /// overwrites what is there.
    public func prepare(userName: String = NSFullUserName()) {
        let manager = FileManager.default
        try? manager.createDirectory(at: memory, withIntermediateDirectories: true)
        try? manager.createDirectory(at: files, withIntermediateDirectories: true)
        write(root.appendingPathComponent("README.md"), """
        # Aero

        This folder is Aero's memory and the files it keeps for you. Everything here stays on this Mac.

        - `memory/`: what Aero knows about you, the people in your life, how you like things done and what's going on.
          `MEMORY.md` lists the files. Read them, fix them, delete what you don't want remembered.
        - `files/`: things Aero saved for you.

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
