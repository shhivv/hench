import HenchBrowser
import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

/// Work in Hench's browser shows as steps named after the page's controls, and its page is the live picture.
final class BrowserStepsTests: XCTestCase {
    func testBrowserStepsAreNamedAfterThePageAndItsControls() {
        var describer = StepDescriber()
        let open = describer.describe(tool: "mcp__hench__web_open", input: ["url": "https://www.opentable.com/r/lupa"])
        XCTAssertEqual(open.title, "Opening opentable.com")
        XCTAssertEqual(open.app?.name, BrowserOperations.appName)
        describer.learn(tool: "mcp__hench__web_open", input: [:], output: [
            "url": "https://www.opentable.com/r/lupa", "title": "Lupa",
            "page": "# Lupa\n[e3] combobox \"Party size\" = \"2 people\" options: 1 | 2\n[e7] button \"Book now\" (submits the form)",
        ])
        XCTAssertEqual(describer.describe(tool: "mcp__hench__web_click", input: ["ref": "e7"]).title, "Clicking “Book now”")
        XCTAssertEqual(describer.describe(tool: "web_select", input: ["ref": "e3", "option": "4"]).title, "Choosing “4” in “Party size”")
        XCTAssertEqual(describer.describe(tool: "web_read", input: [:]).title, "Looking at opentable.com")
        XCTAssertEqual(describer.describe(tool: "web_click", input: ["ref": "e99"]).title, "Clicking on opentable.com")
        for name in BrowserOperations.names {
            XCTAssertTrue(PlannerConfiguration.allowedTools.contains(name), "Claude gets \(name)")
        }
    }

    func testTheLivePictureIsTheBrowsersPageWhileTheWorkIsThere() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-browser-steps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false,
                                             startKillSwitch: false, persistTasks: false), screen: TestScreen(locked: true))
        let harness = ScriptedHarness()
        harness.then(.init(updates: [
            .toolStarted(id: "w1", name: "mcp__hench__web_open", input: ["url": "https://example.com"]),
            .toolFinished(id: "w1", output: #"{"url":"https://example.com/","title":"Example","page":"Hello"}"#, isError: false),
        ], waits: true))
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                                   version: "test", harness: harness, home: HenchHome(root: root.appendingPathComponent("home")),
                                   browserPicture: { _, _ in (jpeg, 1280, 860, "Example") })
        await link.start()
        let phone = PairedDevice(id: "icloud:phone-1", name: "iPhone", model: "", os: "", appVersion: "", tokenHash: "", pairedAt: 0, lastSeenAt: 0)
        _ = try await link.handleCloud("message.send", ["type": "message.send", "text": "Look up example.com"], device: phone)
        let deadline = Date().addingTimeInterval(5)
        var picture: LinkFrame?
        while picture == nil, Date() < deadline {
            picture = await link.livePicture()
            if picture == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        XCTAssertEqual(picture?.jpeg, jpeg, "the page, while the computer is locked and with no Screen Recording")
        XCTAssertEqual(picture?.app, BrowserOperations.appName)
        XCTAssertEqual(picture?.window, "Example")
        let step = await link.allThreads().first { $0.isMain }?.events.first { $0.kind == "step" }
        XCTAssertEqual(step?.title, "Opening example.com", "a browser step isn't refused while locked")
        XCTAssertEqual(step?.status, "done")
        harness.current?.release()
        await link.stop()
    }
}

final class MusicStepTests: XCTestCase {
    func testMusicStepsSayWhatHappened() {
        let describer = StepDescriber(lookUpApp: { _ in nil })
        XCTAssertEqual(describer.describe(tool: "music", input: ["action": "next"]).title, "Skipping to the next song")
        XCTAssertEqual(describer.describe(tool: "music", input: ["action": "volume", "level": 30]).title, "Setting the volume to 30")
        XCTAssertTrue(PlannerConfiguration.allowedTools.contains("music"), "Claude gets it")
    }
}
