import Foundation

/// A bidirectional stream of JSON-RPC messages, one per line (MCP's stdio framing, reused for sockets).
public protocol Transport: AnyObject, Sendable {
    /// Lines from the peer, without the newline. Finishes when the peer closes or the transport is closed.
    /// Iterate it once.
    var incoming: AsyncStream<Data> { get }

    /// Sends one message; the transport adds the newline. Throws once the transport can no longer write.
    func send(_ message: Data) async throws

    /// Closes the sending side only, so the peer sees end of input but can still answer.
    func closeWrite()

    /// Closes both sides.
    func close()
}

/// Why a transport could not do what was asked.
public enum TransportError: Error, Hashable, Sendable, CustomStringConvertible {
    /// The transport, or its sending side, is closed.
    case closed
    /// A system call failed.
    case system(call: String, errno: Int32)
    /// The socket path does not fit in `sockaddr_un` (104 bytes on macOS).
    case pathTooLong(String)
    /// The socket's directory is not a private directory of this user's.
    case insecureDirectory(String)
    /// Another server is already listening on the path.
    case addressInUse(String)
    /// Something other than a socket is at the path.
    case notASocket(String)

    public var description: String {
        switch self {
        case .closed: return "The connection is closed"
        case .system(let call, let code): return "\(call) failed: \(String(cString: strerror(code)))"
        case .pathTooLong(let path): return "Socket path is too long: \(path)"
        case .insecureDirectory(let path): return "Socket directory is not private to this user: \(path)"
        case .addressInUse(let path): return "Another server is listening on \(path)"
        case .notASocket(let path): return "Not a socket: \(path)"
        }
    }

    static func lastError(_ call: String) -> TransportError { .system(call: call, errno: errno) }
}

/// Splits a byte stream into lines. Carriage returns before a newline are dropped and empty lines skipped.
struct LineSplitter {
    struct Overflow: Error {}

    let maxLineBytes: Int
    private var pending: [UInt8] = []

    init(maxLineBytes: Int) { self.maxLineBytes = maxLineBytes }

    /// The complete lines the chunk finishes. Throws when a line outgrows `maxLineBytes`.
    mutating func append(_ chunk: UnsafeRawBufferPointer) throws -> [Data] {
        var lines: [Data] = []
        var start = 0
        for index in 0..<chunk.count where chunk[index] == 0x0A {
            pending.append(contentsOf: chunk[start..<index])
            if let line = take() { lines.append(line) }
            start = index + 1
        }
        pending.append(contentsOf: chunk[start..<chunk.count])
        if pending.count > maxLineBytes { throw Overflow() }
        return lines
    }

    /// The last line, when the stream ended without a newline.
    mutating func finish() -> Data? { take() }

    private mutating func take() -> Data? {
        defer { pending.removeAll(keepingCapacity: true) }
        if pending.last == 0x0D { pending.removeLast() }
        return pending.isEmpty ? nil : Data(pending)
    }
}
