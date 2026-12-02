import Foundation
import HostKit

/// Everything on a pasteboard at one moment: every item, every type, the exact bytes. Saved to disk before the
/// host changes the clipboard, so it can be put back even after a crash.
public struct ClipboardArchive: Codable, Hashable, Sendable {
    public struct Representation: Codable, Hashable, Sendable {
        /// A uniform type identifier, such as public.utf8-plain-text.
        public var type: String
        public var data: Data
    }

    public struct Item: Codable, Hashable, Sendable {
        /// In the order the pasteboard listed them, most preferred first.
        public var representations: [Representation]
    }

    public var items: [Item]
    /// The pasteboard's change count when the snapshot was taken.
    public var changeCount: Int
    public var capturedAtMs: Int64
    /// SHA-256 of the text the host put on the clipboard after this snapshot. Restoring checks the clipboard
    /// still holds it, so a later copy by the user is never overwritten.
    public var replacedBy: String?

    /// Total bytes held.
    public var byteCount: Int { items.reduce(0) { $0 + $1.representations.reduce(0) { $0 + $1.data.count } } }

    /// Writes the archive as a binary property list readable only by the user.
    public func save(to url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try encoder.encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func load(from url: URL) throws -> ClipboardArchive {
        do {
            return try PropertyListDecoder().decode(ClipboardArchive.self, from: Data(contentsOf: url))
        } catch {
            throw HostError(.notFound, "Could not read the clipboard archive \(url.path): \(error.localizedDescription)")
        }
    }

    /// SHA-256 of text, as `replacedBy` records it.
    static func fingerprint(_ text: String) -> String { HostHash.hex(Data(text.utf8)) }
}
