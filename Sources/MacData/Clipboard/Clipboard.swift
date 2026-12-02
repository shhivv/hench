import AppKit
import Foundation
import HostKit

/// Whether this process may read the pasteboard without the system asking the user (macOS 15.4+).
public enum ClipboardAccess: String, Codable, Sendable {
    case allowed
    /// Reading would show the user a pasteboard-access alert.
    case ask
    case denied
}

/// What a clipboard write did.
public struct ClipboardChange: Codable, Hashable, Sendable {
    /// Where the earlier contents were saved; a `.restoreClipboard` undo puts them back.
    public var archive: String
    public var previousItems: Int
    public var previousBytes: Int

    enum CodingKeys: String, CodingKey {
        case archive
        case previousItems = "previous_items", previousBytes = "previous_bytes"
    }
}

/// The clipboard: snapshots of every item and type, exact restores, and text reads and writes. Reading the
/// general pasteboard can show the user an alert, so reads refuse with `consent_required` unless the user has
/// allowed this app or the caller passes `allowPrompt`.
public final class Clipboard: @unchecked Sendable {
    public let pasteboard: NSPasteboard
    /// Where `writeText` saves the earlier contents.
    public let archiveDirectory: URL

    public init(pasteboard: NSPasteboard = .general, archiveDirectory: URL = Clipboard.defaultArchiveDirectory) {
        self.pasteboard = pasteboard
        self.archiveDirectory = archiveDirectory
    }

    /// `~/Library/Application Support/Third Hand/clipboard`.
    public static var defaultArchiveDirectory: URL {
        URL(fileURLWithPath: PathResolver.home).appendingPathComponent("Library/Application Support/Third Hand/clipboard", isDirectory: true)
    }

    /// Whether reading would be allowed silently.
    public var readAccess: ClipboardAccess {
        guard #available(macOS 15.4, *) else { return .allowed }
        switch pasteboard.accessBehavior {
        case .alwaysAllow: return .allowed
        case .alwaysDeny: return .denied
        default: return .ask
        }
    }

    /// Every item and every type on the pasteboard, byte for byte.
    public func snapshot(allowPrompt: Bool = false) throws -> ClipboardArchive {
        try checkRead(allowPrompt)
        let changeCount = pasteboard.changeCount
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            ClipboardArchive.Item(representations: item.types.compactMap { type in
                item.data(forType: type).map { ClipboardArchive.Representation(type: type.rawValue, data: $0) }
            })
        }
        return ClipboardArchive(items: items, changeCount: changeCount, capturedAtMs: HostClock.epochMs())
    }

    /// Puts an archive back exactly: the same items, types and bytes, in order.
    public func restore(_ archive: ClipboardArchive) throws {
        pasteboard.clearContents()
        guard !archive.items.isEmpty else { return }
        let items = archive.items.map { archived -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for representation in archived.representations {
                item.setData(representation.data, forType: NSPasteboard.PasteboardType(representation.type))
            }
            return item
        }
        guard pasteboard.writeObjects(items) else { throw HostError(.commandFailed, "Could not restore the clipboard") }
    }

    /// The clipboard's plain text, if it has any.
    public func readText(allowPrompt: Bool = false) throws -> String? {
        try checkRead(allowPrompt)
        return pasteboard.string(forType: .string)
    }

    /// Replaces the clipboard with text. The earlier contents are saved first and recorded as
    /// `.clipboardChanged` with a `.restoreClipboard` undo, cleaned up by default.
    @discardableResult
    public func writeText(_ text: String, ledger: LedgerRecorder? = nil, allowPrompt: Bool = false) throws -> ClipboardChange {
        var archive = try snapshot(allowPrompt: allowPrompt)
        archive.replacedBy = ClipboardArchive.fingerprint(text)
        let url = archiveDirectory.appendingPathComponent("clipboard-\(HostClock.epochMs())-\(UUID().uuidString.prefix(8)).plist")
        try archive.save(to: url)
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            try? restore(archive)
            throw HostError(.commandFailed, "Could not put text on the clipboard")
        }
        ledger?.record(LedgerEntry(
            kind: .clipboardChanged, subject: ["characters": .number(Double(text.count)), "archive": .string(url.path)],
            undo: .restoreClipboard(archive: url.path), cleanupByDefault: true
        ))
        return ClipboardChange(archive: url.path, previousItems: archive.items.count, previousBytes: archive.byteCount)
    }

    /// Restores a saved archive, for a `.restoreClipboard` undo. Refuses with `stale_state` when the clipboard
    /// no longer holds what the host put there (the user copied something since).
    public func restore(archiveAt path: String, allowPrompt: Bool = false) throws {
        let archive = try ClipboardArchive.load(from: URL(fileURLWithPath: path))
        if let expected = archive.replacedBy {
            let current = try readText(allowPrompt: allowPrompt).map(ClipboardArchive.fingerprint)
            guard current == expected else {
                throw HostError(.staleState, "The clipboard changed after the host wrote it; it was left as it is")
            }
        }
        try restore(archive)
    }

    private func checkRead(_ allowPrompt: Bool) throws {
        switch readAccess {
        case .allowed: return
        case .denied: throw HostError.permission("The user has denied this app access to the clipboard")
        case .ask:
            guard allowPrompt else {
                throw HostError(.consentRequired, "Reading the clipboard would ask the user for permission; pass allow_prompt to ask")
            }
        }
    }
}
