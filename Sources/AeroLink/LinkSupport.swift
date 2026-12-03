import CryptoKit
import Foundation

/// A failure of Aero Link, with the code the phone sees and a sentence it can show.
public struct LinkError: Error, CustomStringConvertible, Sendable {
    public let code: String
    public let message: String

    public init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }

    public var description: String { "\(code): \(message)" }

    static func identity(_ message: String) -> LinkError { LinkError("internal", message) }
    static func invalid(_ message: String) -> LinkError { LinkError("invalid_request", message) }
    static func notFound(_ message: String) -> LinkError { LinkError("not_found", message) }
    static let unauthorized = LinkError("unauthorized", "This iPhone is not paired with this Mac. Scan the code in Aero on the Mac again.")
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func random(bytes: Int) -> String {
        encode(Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }))
    }
}

public enum LinkClock {
    public static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

/// SHA-256, hex.
func sha256Hex(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// Equal strings, compared in time that does not depend on where they differ.
func constantTimeEqual(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8), y = Array(b.utf8)
    guard x.count == y.count else { return false }
    var difference: UInt8 = 0
    for index in x.indices { difference |= x[index] ^ y[index] }
    return difference == 0
}

/// Writes JSON to `url` atomically, readable only by the user. `readable`: indented, with ISO 8601 dates (read it
/// back with `readPrivately`).
func writePrivately<T: Encodable>(_ value: T, to url: URL, readable: Bool = false) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let encoder = JSONEncoder()
    encoder.outputFormatting = readable ? [.sortedKeys, .prettyPrinted] : [.sortedKeys]
    if readable { encoder.dateEncodingStrategy = .iso8601 }
    let data = try encoder.encode(value)
    try data.write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

/// Reads what `writePrivately(_:to:readable: true)` wrote.
func readPrivately<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(type, from: data)
}
