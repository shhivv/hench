import AppKit
import Foundation
import HostKit

/// Every item on a pasteboard with every type's data, in order, so the host can put the user's clipboard
/// back exactly as it was.
public struct ClipboardArchive: Codable, Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable {
        public var type: String
        public var data: Data
    }

    public var items: [[Entry]]

    /// Where archives wait for the `.restoreClipboard` undo: private to the user, removed once restored.
    public static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("com.thirdhand.host/clipboard", isDirectory: true)
    }

    /// Reads every item and type now on the pasteboard. Promised data is fetched from the app that promised it.
    public static func capture(_ pasteboard: NSPasteboard) -> ClipboardArchive {
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { Entry(type: type.rawValue, data: $0) } }
        }
        return ClipboardArchive(items: items.filter { !$0.isEmpty })
    }

    /// Replaces the pasteboard's contents with the archive's; true when it was written.
    @discardableResult
    public func restore(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        guard !items.isEmpty else { return true }
        let objects = items.map { entries -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for entry in entries { item.setData(entry.data, forType: NSPasteboard.PasteboardType(entry.type)) }
            return item
        }
        return pasteboard.writeObjects(objects)
    }

    /// Writes the archive to a file only the user can read, and returns its path.
    public func save(in directory: URL = ClipboardArchive.directory) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent("\(UUID().uuidString).plist")
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard manager.createFile(atPath: url.path, contents: try encoder.encode(self), attributes: [.posixPermissions: 0o600]) else {
            throw HostError.internalError("Could not save the clipboard to \(url.path)")
        }
        return url
    }

    public static func load(_ path: String) throws -> ClipboardArchive {
        try PropertyListDecoder().decode(ClipboardArchive.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }

    /// The `.restoreClipboard(archive:)` undo: puts the archive at `path` back on the pasteboard and deletes it.
    /// A missing archive means the clipboard was already put back, and is not an error.
    public static func restoreArchive(at path: String, to pasteboard: NSPasteboard = .general) throws {
        guard FileManager.default.fileExists(atPath: path) else { return }
        guard try load(path).restore(to: pasteboard) else {
            throw HostError.internalError("Could not put the clipboard back from \(path)")
        }
        try? FileManager.default.removeItem(atPath: path)
    }
}
