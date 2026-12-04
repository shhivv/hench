import Foundation
import HostKit
import XCTest
@testable import AeroLink

/// The planner as the app runs it: the person's Claude Code, signed in, reaching the installed Aero through
/// `Aero mcp`. Runs only with AERO_LIVE_PLANNER=1 (it uses the Claude plan) and needs Aero.app running.
final class LivePlannerTests: XCTestCase {
    func testThePlannerUsesAerosToolsAndAnswers() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERO_LIVE_PLANNER"] == "1", "set AERO_LIVE_PLANNER=1 to run")
        let claude = try XCTUnwrap(ClaudeCode.locate(), "Claude Code is not installed")
        XCTAssertTrue(ClaudeCode.signedIn(claude).signedIn, "Claude Code is not signed in")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let aero = root.appendingPathComponent("Hench.app/Contents/MacOS/Hench").path
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aero-planner-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = PlannerConfiguration(claudePath: claude, aeroExecutable: aero, workingDirectory: directory)
        let process = try PlannerProcess(configuration: configuration,
                                         request: "Which apps are running on my Mac right now? Use the apps tool once, then answer in one short sentence.",
                                         session: UUID().uuidString.lowercased(), resume: false)
        var parser = PlannerStreamParser()
        var updates: [PlannerUpdate] = []
        for try await line in process.lines { updates += parser.consume(line) }
        let exit = await process.waitForExit()
        XCTAssertEqual(exit, 0, process.errorText)
        XCTAssertEqual(updates.first, .started(aeroConnected: true), "Hench SDK must connect through the bridge")
        let tools = updates.compactMap { update -> String? in
            if case .toolStarted(_, let name, _) = update { return name }
            return nil
        }
        XCTAssertTrue(tools.contains("mcp__aero__apps"), "\(tools)")
        guard case .finished(let result, let error) = updates.last else { return XCTFail("no result: \(updates.suffix(3))") }
        XCTAssertNil(error)
        XCTAssertFalse((result ?? "").isEmpty)
        print("planner said: \(result ?? "")")
    }
}
