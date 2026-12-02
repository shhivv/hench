import Foundation
import HostKit

/// A Spotlight search, run by `/usr/bin/mdfind` within the given folders.
public struct FileSearchQuery: Codable, Hashable, Sendable {
    /// Part of the file name, matched case- and diacritic-insensitively.
    public var name: String?
    /// Text the file contains.
    public var content: String?
    /// A Spotlight query used as given (`kMDItemContentType == "com.adobe.pdf"`), combined with the others.
    public var rawQuery: String?
    /// Folders to search; the home folder when empty.
    public var onlyIn: [String]
    public var limit: Int
    public var timeout: Duration

    public init(name: String? = nil, content: String? = nil, rawQuery: String? = nil, onlyIn: [String] = [], limit: Int = 200,
                timeout: Duration = .seconds(20)) {
        self.name = name; self.content = content; self.rawQuery = rawQuery; self.onlyIn = onlyIn; self.limit = limit
        self.timeout = timeout
    }

    /// The Spotlight query string. Caller text is quoted and its wildcards escaped, so it matches literally.
    public func spotlightQuery() throws -> String {
        var clauses: [String] = []
        if let name, !name.isEmpty { clauses.append("kMDItemFSName == \"*\(Self.escape(name))*\"cd") }
        if let content, !content.isEmpty { clauses.append("kMDItemTextContent == \"*\(Self.escape(content))*\"cd") }
        if let rawQuery, !rawQuery.trimmingCharacters(in: .whitespaces).isEmpty { clauses.append("(\(rawQuery))") }
        guard !clauses.isEmpty else { throw HostError.invalidArguments("search needs a name, content or query") }
        return clauses.joined(separator: " && ")
    }

    static func escape(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if character == "\\" || character == "\"" || character == "*" { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }
}

extension FileOps {
    /// Finds files with Spotlight. Results in protected locations are left out.
    public func search(_ query: FileSearchQuery) async throws -> FileSearchResult {
        guard query.limit > 0 else { throw HostError.invalidArguments("limit must be positive") }
        let spotlight = try query.spotlightQuery()
        let folders = try (query.onlyIn.isEmpty ? [PathResolver.home] : query.onlyIn).map { folder -> String in
            let canonical = try protectedPaths.check(folder, .read)
            guard FileOps.isDirectory(canonical) else { throw HostError.notFound("No folder at \(folder)") }
            return canonical
        }
        // -0 separates results with NUL, so names containing newlines survive.
        let argv = ["/usr/bin/mdfind", "-0"] + folders.flatMap { ["-onlyin", $0] } + [spotlight]
        let result = try await shell.run(.argv(argv), timeout: query.timeout, outputLimit: 8 << 20)
        guard result.exitCode == 0 || result.timedOut else {
            throw HostError(.commandFailed, "Spotlight search failed: \(result.stderr.prefix(300))", details: ["query": .string(spotlight)])
        }
        let found = result.stdout.split(separator: "\0").map(String.init)
            .filter { protectedPaths.allows($0, .read, followFinal: false) }
        return FileSearchResult(
            query: spotlight, paths: Array(found.prefix(query.limit)),
            truncated: found.count > query.limit || result.stdoutTruncated || result.timedOut
        )
    }
}
