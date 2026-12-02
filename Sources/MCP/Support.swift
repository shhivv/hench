// MCP: the Model Context Protocol server, its transports, and the bridge a planner reaches the host through.
// Pure protocol plus POSIX and Security.framework; it depends on HostKit only.
import Foundation
import HostKit

let log = HostLog.logger("mcp")

/// A value guarded by a lock, for state that synchronous code on any thread reads and writes.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    @discardableResult
    func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    var current: Value { withLock { $0 } }
}

/// JSON text on the wire: compact, keys sorted, slashes unescaped.
enum Wire {
    static func encode(_ value: JSONValue) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(value) { return data }
        // NaN and infinity have no JSON form; send null rather than drop the whole message.
        return (try? encoder.encode(finite(value))) ?? Data("null".utf8)
    }

    static func text(_ value: JSONValue) -> String { String(decoding: encode(value), as: UTF8.self) }

    /// Parses JSON text. JSONSerialization is several times faster than the Codable path for large messages.
    static func decode(_ data: Data) throws -> JSONValue {
        JSONValue(any: try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    private static func finite(_ value: JSONValue) -> JSONValue {
        switch value {
        case .number(let number) where !number.isFinite: return .null
        case .array(let items): return .array(items.map(finite))
        case .object(let object): return .object(object.mapValues(finite))
        default: return value
        }
    }
}

/// ISO 8601 timestamps as MCP task records carry them.
enum Timestamp {
    static func string(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
