import Foundation
import XCTest
@testable import HenchLink
import HenchSDK
import HostEngine
import HostKit

/// Hench's agent loop with the real pieces: Hench SDK served over a Unix socket, as the app serves it, and (when
/// ANTHROPIC_API_KEY is set, with Hench running) the Claude API itself.
final class LiveAPIHarnessTests: XCTestCase {
    func testHenchOwnToolsOverASocket() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ah-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                             persistTasks: false))
        HostSetup.install(on: host)
        let server = HenchServer(host: host)
        let socket = root.appendingPathComponent("s").path
        try server.listen(path: socket, policy: .sameUser)

        let box = try await HostSocketTools(socketPath: socket).open()
        let names = Set(box.definitions.compactMap { $0["name"]?.stringValue })
        XCTAssertEqual(names, Set(PlannerConfiguration.allowedTools).intersection(names), "only the allowed tools")
        XCTAssertTrue(names.isSuperset(of: ["observe", "act", "apps", "file_write"]), "\(names.sorted())")
        XCTAssertTrue(names.isDisjoint(with: PlannerConfiguration.deniedTools))
        XCTAssertTrue(box.definitions.allSatisfy { $0["input_schema"]?["type"] == "object" && $0["description"] != nil })

        let apps = await box.call("apps", input: [:])
        let refused = await box.call("shell_run", input: ["command": "true"])
        let wrong = await box.call("file_read", input: [:])
        await box.close()
        await server.shutdown()
        XCTAssertFalse(apps.isError, apps.text)
        XCTAssertTrue(apps.text.contains("Finder"), apps.text)
        XCTAssertTrue(refused.isError, "a tool Hench doesn't offer the planner can't be called")
        XCTAssertTrue(wrong.isError, "a call without its required input fails as the tool's error: \(wrong.text)")
    }

    func testATurnOnTheClaudeAPIWithTheMacsTools() async throws {
        let key = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"]
        try XCTSkipUnless(key?.isEmpty == false && ProcessInfo.processInfo.environment["HENCH_LIVE_HOST"] == "1",
                          "set ANTHROPIC_API_KEY and HENCH_LIVE_HOST=1 with Hench running")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hench-live-api-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let harness = ClaudeAPIHarness(endpoint: .anthropic(apiKey: { key }), directory: directory)
        let home = HenchHome(root: directory.appendingPathComponent("home"))
        home.prepare(userName: "Test Person")
        let run = try harness.start(HenchInstructions.turnContext(memory: home.briefing()) + "\n\nWhich apps are open on my Mac?",
                                    instructions: HenchInstructions.make(home: home), session: "live", resume: false)
        var tools: [String] = []
        var words: [String: String] = [:]
        for await update in run.updates {
            if case .toolStarted(_, let name, _) = update { tools.append(name) }
            if case .textEnded(let id, let text) = update { words[id] = text }
        }
        let failure = await run.ended()
        print("tools: \(tools) words: \(words.values.sorted())")
        XCTAssertNil(failure)
        XCTAssertTrue(tools.contains("apps") || tools.contains("windows"), "\(tools)")
        XCTAssertFalse(words.isEmpty)
    }
}
