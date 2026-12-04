import Foundation
import XCTest
@testable import HenchLink

/// Hench's conversation with the real planner (the person's Claude Code, through the installed Hench.app's bridge):
/// small talk takes no tools, and something worth remembering is saved to the memory folder. Runs only with
/// HENCH_LIVE_PLANNER=1; the memory folder is a temporary one, so nothing is written to the real ~/Hench.
final class LiveMemoryTests: XCTestCase {
    private func run(_ text: String, home: HenchHome, session: String, resume: Bool) async throws -> (tools: [String], answer: String) {
        let claude = try XCTUnwrap(ClaudeCode.locate(), "Claude Code is not installed")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let harness = ClaudeCodeHarness(henchExecutable: root.appendingPathComponent("Hench.app/Contents/MacOS/Hench").path,
                                        workingDirectory: home.root.appendingPathComponent(".planner"), override: claude)
        _ = await harness.check()
        let run = try harness.start(text, instructions: HenchInstructions.make(home: home), session: session, resume: resume)
        var tools: [String] = []
        var texts: [String: String] = [:]
        for await update in run.updates {
            switch update {
            case .toolStarted(_, let name, _): tools.append(name)
            case .textEnded(let id, let text): texts[id] = text
            default: break
            }
        }
        let failure = await run.ended()
        XCTAssertNil(failure)
        return (tools, texts.values.joined(separator: " "))
    }

    func testSmallTalkTakesNoToolsAndAFactIsRemembered() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HENCH_LIVE_PLANNER"] == "1", "set HENCH_LIVE_PLANNER=1 to run")
        let home = HenchHome(root: FileManager.default.temporaryDirectory.appendingPathComponent("hench-home-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: home.root) }
        home.prepare(userName: "Test Person")
        let session = UUID().uuidString.lowercased()

        let hello = try await run("hey, how's it going?", home: home, session: session, resume: false)
        print("small talk: \(hello.answer) tools: \(hello.tools)")
        XCTAssertTrue(hello.tools.isEmpty, "small talk needs no tools: \(hello.tools)")
        XCTAssertFalse(hello.answer.isEmpty)

        let fact = try await run("btw my sister's name is Priya, she lives in Toronto and her birthday is March 3",
                                 home: home, session: session, resume: true)
        print("fact: \(fact.answer) tools: \(fact.tools)")
        let saved = (try? FileManager.default.subpathsOfDirectory(atPath: home.memory.path)) ?? []
        let texts = saved.compactMap { try? String(contentsOf: home.memory.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n")
        print("memory files: \(saved)")
        XCTAssertTrue(texts.contains("Priya"), "the fact is saved in the memory folder: \(saved)")
        XCTAssertTrue(fact.tools.allSatisfy { $0.hasPrefix("mcp__hench__file") }, "remembering takes only the file tools: \(fact.tools)")
    }
}
