import Foundation
import HostKit
import XCTest
@testable import MCP

struct TimedOut: Error, CustomStringConvertible {
    let what: String
    var description: String { "Timed out waiting for \(what)" }
}

/// Everything one end received, with waiting by predicate.
actor Inbox {
    private(set) var messages: [JSONValue] = []
    private(set) var closed = false

    func add(_ message: JSONValue) { messages.append(message) }
    func close() { closed = true }

    func wait(_ what: String, timeout: TimeInterval = 5, where predicate: @Sendable (JSONValue) -> Bool) async throws -> JSONValue {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let match = messages.first(where: predicate) { return match }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw TimedOut(what: what)
    }
}

/// A client end that speaks raw JSON lines, for checking the wire format exactly.
final class RawPeer: @unchecked Sendable {
    let transport: Transport
    let inbox = Inbox()

    init(_ transport: Transport) {
        self.transport = transport
        let inbox = self.inbox
        Task {
            for await line in transport.incoming {
                await inbox.add((try? Wire.decode(line)) ?? .string(String(decoding: line, as: UTF8.self)))
            }
            await inbox.close()
        }
    }

    func send(_ message: JSONValue) async throws { try await transport.send(Wire.encode(message)) }
    func sendRaw(_ text: String) async throws { try await transport.send(Data(text.utf8)) }

    func request(_ id: JSONValue, _ method: String, _ params: JSONValue = [:]) async throws {
        try await send(["jsonrpc": "2.0", "id": id, "method": .string(method), "params": params])
    }

    func notify(_ method: String, _ params: JSONValue = [:]) async throws {
        try await send(["jsonrpc": "2.0", "method": .string(method), "params": params])
    }

    func cancel(_ id: JSONValue) async throws { try await notify("notifications/cancelled", ["requestId": id, "reason": "test"]) }

    /// The reply (result or error) to a request id.
    func reply(_ id: JSONValue, timeout: TimeInterval = 5) async throws -> JSONValue {
        try await inbox.wait("reply to \(id)", timeout: timeout) { $0["id"] == id && $0["method"] == nil }
    }

    /// The result of a request; fails the test on an error reply.
    func result(_ id: JSONValue, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) async throws -> JSONValue {
        let reply = try await reply(id, timeout: timeout)
        guard let result = reply["result"] else {
            XCTFail("Expected a result for \(id), got \(Wire.text(reply))", file: file, line: line)
            return .null
        }
        return result
    }

    /// The first notification with this method.
    func notification(_ method: String, timeout: TimeInterval = 5, where predicate: @escaping @Sendable (JSONValue) -> Bool = { _ in true }) async throws -> JSONValue {
        try await inbox.wait(method, timeout: timeout) { $0["method"] == .string(method) && predicate($0) }
    }

    /// Whether anything ever answered this id.
    func hasReply(_ id: JSONValue) async -> Bool {
        await inbox.messages.contains { $0["id"] == id && $0["method"] == nil }
    }

    func initialize(_ version: String = "2025-06-18") async throws -> JSONValue {
        try await request("init", "initialize", ["protocolVersion": .string(version), "capabilities": [:], "clientInfo": ["name": "test", "version": "0"]])
        let result = try await result("init")
        try await notify("notifications/initialized")
        return result
    }
}

/// Opened by a test to let a tool finish.
actor Gate {
    private var open = false
    func release() { open = true }
    var isOpen: Bool { open }

    /// Waits until released; throws when the caller is cancelled.
    func pass() async throws {
        while !open { try await Task.sleep(nanoseconds: 2_000_000) }
    }
}

/// What tools did, in order.
actor Recorder {
    private(set) var events: [String] = []
    func add(_ event: String) { events.append(event) }

    func wait(for event: String, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !events.contains(event) {
            guard Date() < deadline else { throw TimedOut(what: event) }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}

/// The 2026-07-28 `_meta` a modern client puts on every request.
func modernMeta(tasks: Bool = false, logLevel: String? = nil, progressToken: JSONValue? = nil, version: String = "2026-07-28") -> JSONValue {
    var meta: [String: JSONValue] = [
        "io.modelcontextprotocol/protocolVersion": .string(version),
        "io.modelcontextprotocol/clientCapabilities": tasks ? ["extensions": ["io.modelcontextprotocol/tasks": [:]]] : [:],
        "io.modelcontextprotocol/clientInfo": ["name": "modern-test", "version": "1"],
    ]
    if let logLevel { meta["io.modelcontextprotocol/logLevel"] = .string(logLevel) }
    if let progressToken { meta["progressToken"] = progressToken }
    return .object(meta)
}
