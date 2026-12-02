import Foundation

/// What a file operation changed.
public struct FileChange: Codable, Hashable, Sendable {
    /// created, modified, moved, copied, trashed, directory_created or unchanged.
    public var change: String
    public var path: String
    /// The source of a move or copy.
    public var from: String?
    /// The copy of the earlier contents, when the operation replaced something.
    public var backup: String?
    /// Where the item went in the Trash.
    public var trashedTo: String?
    public var bytes: Int?
    /// Directories created on the way, outermost first.
    public var createdDirectories: [String]

    public init(change: String, path: String, from: String? = nil, backup: String? = nil, trashedTo: String? = nil, bytes: Int? = nil,
                createdDirectories: [String] = []) {
        self.change = change; self.path = path; self.from = from; self.backup = backup; self.trashedTo = trashedTo
        self.bytes = bytes; self.createdDirectories = createdDirectories
    }

    enum CodingKeys: String, CodingKey {
        case change, path, from, backup, bytes
        case trashedTo = "trashed_to", createdDirectories = "created_directories"
    }
}

/// Part or all of a file's contents.
public struct FileContents: Codable, Hashable, Sendable {
    public var path: String
    /// The contents as text, for `readText`.
    public var text: String?
    /// The raw bytes, for `readData` (base64 in JSON).
    public var data: Data?
    /// The file's full size in bytes.
    public var size: Int
    public var offset: Int
    /// More of the file follows what was returned.
    public var truncated: Bool
    /// The text was not valid UTF-8; invalid bytes were replaced.
    public var lossy: Bool

    enum CodingKeys: String, CodingKey { case path, text, data, size, offset, truncated, lossy }
}

/// A file's metadata, read without following a final symlink.
public struct FileStat: Codable, Hashable, Sendable {
    public var path: String
    public var exists: Bool
    /// file, directory, symlink or other.
    public var type: String?
    public var size: Int?
    public var created: String?
    public var modified: String?
    /// Octal permission bits, such as "0644".
    public var permissions: String?
    public var owner: String?
    public var readable: Bool?
    public var writable: Bool?
    public var symlinkTarget: String?

    enum CodingKeys: String, CodingKey {
        case path, exists, type, size, created, modified, permissions, owner, readable, writable
        case symlinkTarget = "symlink_target"
    }
}

/// One item in a directory listing.
public struct FileEntry: Codable, Hashable, Sendable {
    public var name: String
    public var path: String
    public var type: String
    public var size: Int?
    public var modified: String?
}

public struct FileListing: Codable, Hashable, Sendable {
    public var path: String
    public var entries: [FileEntry]
    /// The listing stopped at its limit.
    public var truncated: Bool
}

/// Paths a Spotlight search found.
public struct FileSearchResult: Codable, Hashable, Sendable {
    /// The Spotlight query that ran.
    public var query: String
    public var paths: [String]
    public var truncated: Bool
}
