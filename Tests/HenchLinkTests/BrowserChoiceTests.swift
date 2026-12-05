import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

final class BrowserChoiceTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var root: URL!

    override func setUp() {
        suite = "hench-browser-choice-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-browser-\(UUID().uuidString)")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    func testHenchDecidesUntilTheyChooseABrowser() {
        XCTAssertEqual(WebBrowserChoice.current(defaults), .auto)
        WebBrowserChoice.save(.hench, to: defaults)
        XCTAssertEqual(WebBrowserChoice.current(defaults), .hench)
        defaults.set("ask", forKey: WebBrowserChoice.key)
        XCTAssertEqual(WebBrowserChoice.current(defaults), .auto, "asking the first time, as it was, is Hench deciding now")
    }

    func testChooseBrowserKeepsWhatTheySaidToAlwaysUse() async throws {
        let host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false,
                                             startKillSwitch: false, persistTasks: false))
        let registry = OperationRegistry()
        BrowserChoiceOperation.register(registry, suite: suite)
        let operation = try XCTUnwrap(registry.operation(named: BrowserChoiceOperation.name))
        let context = host.context(caller: Caller(.local, name: "test"), session: "s")

        let saved = try await operation.handler(Arguments(["browser": "Theirs"]), context)
        XCTAssertEqual(saved.structured["saved"], "theirs")
        XCTAssertEqual(WebBrowserChoice.current(defaults), .theirs)

        let auto = try await operation.handler(Arguments(["browser": "auto"]), context)
        XCTAssertEqual(auto.structured["saved"], "auto")
        XCTAssertEqual(WebBrowserChoice.current(defaults), .auto)
        _ = try await operation.handler(Arguments(["browser": "theirs"]), context)

        for wrong in ["ask", "firefox", ""] {
            do {
                _ = try await operation.handler(Arguments(["browser": .string(wrong)]), context)
                XCTFail("\(wrong) isn't a choice")
            } catch let error as HostError {
                XCTAssertEqual(error.code, .invalidArguments)
            }
        }
        XCTAssertEqual(WebBrowserChoice.current(defaults), .theirs, "a wrong answer changes nothing")
        XCTAssertTrue(PlannerConfiguration.allowedTools.contains(BrowserChoiceOperation.name), "Claude gets it")
    }

    func testEachMessageSaysWhatTheyChoseAndWhichBrowserIsTheirs() {
        let chrome = DefaultBrowser(name: "Google Chrome", bundleID: "com.google.Chrome")
        let firefox = DefaultBrowser(name: "Firefox", bundleID: "org.mozilla.firefox")
        XCTAssertTrue(chrome.hasTabTools)
        XCTAssertFalse(firefox.hasTabTools)

        XCTAssertEqual(HenchInstructions.browser(.auto, theirs: chrome),
                       "[Browser for websites: yours to pick for each task. Their own is Google Chrome.]")
        XCTAssertEqual(HenchInstructions.browser(.hench, theirs: chrome),
                       "[Browser for websites: Hench's browser, as they chose. Their own is Google Chrome.]")
        XCTAssertEqual(HenchInstructions.browser(.theirs, theirs: chrome), "[Browser for websites: their own, Google Chrome.]")
        XCTAssertTrue(HenchInstructions.browser(.theirs, theirs: firefox).contains("open_url"), "a browser without tab tools opens pages by link")

        let line = HenchInstructions.browser(.auto, theirs: chrome)
        XCTAssertTrue(HenchInstructions.turnContext(memory: nil, browser: line).contains(line))
        XCTAssertFalse(HenchInstructions.turnContext(memory: nil).contains("Browser for websites"))
    }

    func testHenchPicksItsOwnBrowserUnlessTheTaskNeedsTheirs() {
        let instructions = HenchInstructions.make(userName: "Sam", macName: "Sam's Mac", home: HenchHome(root: root))
        XCTAssertTrue(instructions.contains("When it's yours to pick, use Hench's browser"))
        XCTAssertTrue(instructions.contains("\"log in to GitHub\" means signing in to it in Hench's browser"))
        XCTAssertTrue(instructions.contains("Use their own browser only when they ask for it"))
        XCTAssertTrue(instructions.contains("their browser never comes forward"))
        XCTAssertTrue(instructions.contains("Don't ask which"))
        XCTAssertTrue(instructions.contains("call choose_browser"))
    }
}
