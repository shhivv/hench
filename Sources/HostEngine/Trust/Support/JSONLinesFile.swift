import Darwin
import Foundation
import HostKit

/// An append-only JSONL file. Each line is one `write(2)` on an `O_APPEND` descriptor followed by `fsync`,
/// so a crash of the host leaves at most one incomplete last line, which readers skip.
enum JSONLinesFile {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    /// Append one value as a line, creating the file (0600) and its directory (0700) if needed.
    static func append<T: Encodable>(_ value: T, to url: URL) throws {
        var data = try encoder().encode(value)
        data.append(0x0A)
        try appendRaw(data, to: url)
    }

    static func appendRaw(_ data: Data, to url: URL) throws {
        try HostPaths.ensureDirectory(url.deletingLastPathComponent())
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw HostError.internalError("Cannot open \(url.lastPathComponent): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        let written = data.withUnsafeBytes { buffer in write(fd, buffer.baseAddress, buffer.count) }
        guard written == data.count else {
            throw HostError.internalError("Short write to \(url.lastPathComponent): \(String(cString: strerror(errno)))")
        }
        fsync(fd)
    }

    /// Complete lines of the file. A last line without a newline is the write a crash interrupted: left out.
    static func lines(_ url: URL) throws -> [Data] {
        let data = try Data(contentsOf: url)
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
        // The text after the last newline is either empty or an interrupted write.
        lines.removeLast()
        return lines.filter { !$0.isEmpty }
    }

    /// Decoded lines, skipping (and logging) any that do not decode.
    static func decode<T: Decodable>(_ type: T.Type, from url: URL) throws -> [T] {
        let decoder = JSONDecoder()
        return try lines(url).compactMap { line in
            do { return try decoder.decode(T.self, from: line) } catch {
                HostLog.logger("engine").error("Skipping an unreadable line in \(url.lastPathComponent, privacy: .public)")
                return nil
            }
        }
    }

    /// Cut an interrupted last line off, so the next append starts on a fresh line.
    static func repairTail(_ url: URL) throws {
        guard let handle = try? FileHandle(forUpdating: url) else { return }
        defer { try? handle.close() }
        let data = try handle.readToEnd() ?? Data()
        guard let last = data.last, last != 0x0A else { return }
        let keep = data.lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
        try handle.truncate(atOffset: UInt64(keep))
        HostLog.logger("engine").notice("Removed an interrupted line from \(url.lastPathComponent, privacy: .public)")
    }
}
