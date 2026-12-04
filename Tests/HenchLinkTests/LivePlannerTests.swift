import Foundation
import HostKit
import XCTest
@testable import HenchLink

/// The planner as the app runs it: the person's Claude Code, signed in, reaching the installed Hench through
/// `Hench mcp`. Runs only with HENCH_LIVE_PLANNER=1 (it uses the Claude plan) and needs Hench.app running.
final class LivePlannerTests: XCTestCase {
    func testThePlannerUsesHenchToolsAndAnswers() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HENCH_LIVE_PLANNER"] == "1", "set HENCH_LIVE_PLANNER=1 to run")
        let claude = try XCTUnwrap(ClaudeCode.locate(), "Claude Code is not installed")
        XCTAssertTrue(ClaudeCode.signedIn(claude).signedIn, "Claude Code is not signed in")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let hench = root.appendingPathComponent("Hench.app/Contents/MacOS/Hench").path
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hench-planner-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = PlannerConfiguration(claudePath: claude, henchExecutable: hench, workingDirectory: directory)
        let process = try PlannerProcess(configuration: configuration,
                                         request: "Which apps are running on my Mac right now? Use the apps tool once, then answer in one short sentence.",
                                         session: UUID().uuidString.lowercased(), resume: false)
        var parser = PlannerStreamParser()
        var updates: [PlannerUpdate] = []
        for try await line in process.lines { updates += parser.consume(line) }
        let exit = await process.waitForExit()
        XCTAssertEqual(exit, 0, process.errorText)
        XCTAssertEqual(updates.first, .started(henchConnected: true), "Hench SDK must connect through the bridge")
        let tools = updates.compactMap { update -> String? in
            if case .toolStarted(_, let name, _) = update { return name }
            return nil
        }
        XCTAssertTrue(tools.contains("mcp__hench__apps"), "\(tools)")
        guard case .finished(let result, let error) = updates.last else { return XCTFail("no result: \(updates.suffix(3))") }
        XCTAssertNil(error)
        XCTAssertFalse((result ?? "").isEmpty)
        print("planner said: \(result ?? "")")
    }
}
