import Foundation
import HostEngine
import XCTest
@testable import HenchLink

/// A real Mac side for trying the iPhone app (in the Simulator, or a phone on the same network) without the Hench app's
/// window: the link, the planner (the person's signed-in Claude Code, reaching the installed Hench.app through
/// `Hench mcp`) and an action host of its own, on the next free port. Runs only with HENCH_PHONE_HARNESS set to a file:
/// it writes the pairing link there, then serves until a file beside it named `stop` appears, or ten minutes pass.
/// Approvals raised in the installed app are answered there, not on this harness's phone.
final class LivePhoneHarness: XCTestCase {
    func testServeAPhone() async throws {
        guard let path = ProcessInfo.processInfo.environment["HENCH_PHONE_HARNESS"] else {
            throw XCTSkip("set HENCH_PHONE_HARNESS to a file for the pairing link to run")
        }
        let linkFile = URL(fileURLWithPath: path)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hench-phone-harness-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = ActionHost(options: .init(supportDirectory: directory.appendingPathComponent("support"), loadSettings: false,
                                             startKillSwitch: false, persistTasks: false))
        let link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: directory.appendingPathComponent("link"),
                                   henchExecutable: root.appendingPathComponent("Hench.app/Contents/MacOS/Hench").path, version: "harness")
        await link.start()
        for _ in 0..<300 where link.server.port == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        let pairing = try XCTUnwrap(link.pairingLink(), "the link could not listen")
        try pairing.url.write(to: linkFile, atomically: true, encoding: .utf8)
        let stop = linkFile.deletingLastPathComponent().appendingPathComponent("stop")
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline, !FileManager.default.fileExists(atPath: stop.path) {
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        await link.stop()
    }
}
