import Foundation
import HostEngine
import HostKit
import MCP
import XCTest
@testable import HenchSDK

/// A screen the test locks and unlocks.
final class TestScreen: ScreenLockSource, @unchecked Sendable {
    private let lock = NSLock()
    private var locked: Bool

    init(locked: Bool) { self.locked = locked }

    var isLocked: Bool { lock.withLock { locked } }
    func set(locked: Bool) { lock.withLock { self.locked = locked } }
    func changes() -> AsyncStream<Bool> { AsyncStream { _ in } }
}

/// While the screen is locked, tools that need it are refused at once with screen_locked, and say so in their
/// descriptions; the rest keep working.
final class ScreenLockGateTests: XCTestCase {
    private var root: URL!
    private var screen: TestScreen!
    private var host: ActionHost!
    private var ranLog: Ran!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("screen-gate-\(UUID().uuidString)")
        screen = TestScreen(locked: true)
        host = ActionHost(options: .init(supportDirectory: root, loadSettings: false, startKillSwitch: false, persistTasks: false), screen: screen)
        let ran = Ran()
        self.ranLog = ran
        // Stand-ins for a tool that reads windows and one that reads data.
        host.operations.register(OperationSpec(name: "test_window", title: "Window", description: "Reads a window.", inputSchema: Schema.object([:]),
                                               opClass: .observe, group: .driver, readOnly: true, needsScreen: true)) { _, _ in
            ran.add("test_window")
            return OperationResult(["read": true])
        }
        host.operations.register(OperationSpec(name: "test_data", title: "Data", description: "Reads data.", inputSchema: Schema.object([:]),
                                               opClass: .data, group: .data, readOnly: true)) { _, _ in
            ran.add("test_data")
            return OperationResult(["read": true])
        }
        await host.start()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    final class Ran: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func add(_ name: String) { lock.withLock { names.append(name) } }
        var all: [String] { lock.withLock { names } }
    }

    /// Calls tools over MCP, in memory; returns each call's result or error message by id.
    private func call(_ calls: [(String, JSONValue)]) async throws -> [Int: JSONValue] {
        let sdk = HenchServer(host: host)
        let (client, serverEnd) = InMemoryTransport.pair()
        let serving = Task { await sdk.server.serve(serverEnd) }
        func send(_ message: JSONValue) async throws { try await client.send(Data(message.jsonString().utf8)) }
        try await send(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                        "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "0"]]])
        try await send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        for (offset, (name, arguments)) in calls.enumerated() {
            let id = offset + 10
            if name == "tools/list" {
                try await send(["jsonrpc": "2.0", "id": .number(Double(id)), "method": "tools/list"])
            } else {
                try await send(["jsonrpc": "2.0", "id": .number(Double(id)), "method": "tools/call", "params": ["name": .string(name), "arguments": arguments]])
            }
        }
        var answers: [Int: JSONValue] = [:]
        for await line in client.incoming {
            let message = try JSONDecoder().decode(JSONValue.self, from: line)
            guard let id = message["id"]?.intValue, id >= 10 else { continue }
            answers[id - 10] = message
            if answers.count == calls.count { break }
        }
        client.closeWrite()
        await serving.value
        return answers
    }

    func testAToolThatNeedsTheScreenIsRefusedAtOnceWhileItIsLocked() async throws {
        let started = Date()
        let answers = try await call([("test_window", [:]), ("test_data", [:])])
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "refused at once, not after a timeout")
        let refused = try XCTUnwrap(answers[0]?["result"])
        XCTAssertEqual(refused["isError"], true, "\(refused)")
        XCTAssertEqual(refused["structuredContent"]?["code"], "screen_locked", "\(refused)")
        let text = refused["content"]?[0]?["text"]?.stringValue ?? ""
        XCTAssertTrue(text.contains("screen is locked"), text)
        XCTAssertEqual(answers[1]?["result"]?["structuredContent"]?["read"], true, "a tool that doesn't need the screen still works")
        XCTAssertEqual(ranLog.all, ["test_data"], "the refused tool never ran")

        screen.set(locked: false)
        let unlocked = try await call([("test_window", [:])])
        XCTAssertEqual(unlocked[0]?["result"]?["structuredContent"]?["read"], true, "once unlocked it runs")
        XCTAssertEqual(ranLog.all, ["test_data", "test_window"])
    }

    func testToolsThatNeedTheScreenSaySoAndPointElsewhere() async throws {
        let answers = try await call([("tools/list", [:])])
        let tools = answers[0]?["result"]?["tools"]?.arrayValue ?? []
        let window = tools.first { $0["name"] == "test_window" }?["description"]?.stringValue ?? ""
        let data = tools.first { $0["name"] == "test_data" }?["description"]?.stringValue ?? ""
        XCTAssertTrue(window.hasPrefix("Reads a window. Needs the screen"), window)
        XCTAssertTrue(window.contains("use that instead"), window)
        XCTAssertEqual(data, "Reads data.")
    }

    func testATaskStepThatNeedsTheScreenIsRefusedWhileItIsLocked() async throws {
        let spec = TaskSpec(goal: "Read a window", steps: [StepSpec(op: "test_window")])
        let record = try await host.tasks.create(spec: spec, caller: Caller(.local, name: "test"))
        var report: TaskReport?
        for _ in 0..<250 {
            report = try await host.tasks.get(record.id)
            if report?.status.isTerminal == true { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(report?.status, .failed, "\(String(describing: report))")
        XCTAssertEqual(report?.error?.code, .screenLocked)
        XCTAssertEqual(ranLog.all, [])
    }

    func testTheDriverToolsThatNeedTheScreenAreMarked() {
        let registry = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("all"), loadSettings: false,
                                                 startKillSwitch: false, persistTasks: false), screen: screen)
        HostSetup.install(on: registry)
        let marked = Set(registry.operations.all.filter(\.spec.needsScreen).map(\.spec.name))
        XCTAssertEqual(marked, ["windows", "observe", "settle", "wait", "act", "run_command", "screenshot", "read_text", "click_at", "drag",
                                "scroll_at", "press", "type_text"])
    }
}
