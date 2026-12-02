import Foundation
import HostKit
import XCTest
@testable import HostEngine

/// The arc-cua driver's rules that need no live app: snapshot naming, the checks before acting, rendering, and the
/// tool contracts arc-cua's harness relies on.
final class DriverTests: XCTestCase {
    func snapshot(pid: Int32 = 42, elements: [Element]) -> Snapshot {
        Snapshot(pid: pid, windowID: 7, application: "Calculator", window: "Calculator", revision: "r1", elements: elements)
    }

    var elements: [Element] {
        [
            Element(id: "e1", role: "Button", name: "Delete", actions: [.click]),
            Element(id: "e2", role: "TextField", name: "Search", value: .string("cats"), actions: [.setValue, .typeText, .click], focused: true),
            Element(id: "e3", role: "StaticText", name: "Hidden", visible: false),
        ]
    }

    // MARK: Snapshots

    func testSnapshotsAreNamedInOrderAndTheOldestDropped() throws {
        let store = SnapshotStore()
        let names = (0..<(SnapshotStore.capacity + 1)).map { _ in store.keep(snapshot(elements: [])) }
        XCTAssertEqual(names.first, "s1")
        XCTAssertEqual(names.last, "s\(SnapshotStore.capacity + 1)")
        XCTAssertThrowsError(try store.snapshot("s1")) { XCTAssertEqual(HostError.from($0).code, .snapshotExpired) }
        XCTAssertNoThrow(try store.snapshot("s2"))
    }

    func testForgettingAnAppExpiresOnlyItsSnapshots() throws {
        let store = SnapshotStore()
        let mine = store.keep(snapshot(pid: 1, elements: []))
        let other = store.keep(snapshot(pid: 2, elements: []))
        store.forget(pid: 1)
        XCTAssertThrowsError(try store.snapshot(mine))
        XCTAssertNoThrow(try store.snapshot(other))
        store.forget(pid: nil)
        XCTAssertThrowsError(try store.snapshot(other))
    }

    // MARK: Checks before acting (arc-cua's _action)

    func testTargetedActionsNeedAnElementThatOffersThem() {
        let kept = snapshot(elements: elements)
        func code(_ kind: ActionKind, _ element: String?, _ value: JSONValue? = nil) -> HostError.Code? {
            do { _ = try DesktopDriver.validate(kept, kind, element: element, value: value); return nil } catch { return HostError.from(error).code }
        }
        XCTAssertEqual(code(.click, nil), .invalidArguments)
        XCTAssertEqual(code(.click, "e9"), .elementNotFound)
        XCTAssertEqual(code(.setValue, "e1", "x"), .actionNotOffered)
        XCTAssertEqual(code(.setValue, "e2"), .invalidArguments)
        XCTAssertNil(code(.setValue, "e2", "dogs"))
        XCTAssertNil(code(.pressKey, nil))
        XCTAssertNil(code(.hotkey, nil))
        XCTAssertNil(code(.scroll, nil))
        // Drags are done with input events, so an element need not offer them.
        XCTAssertNil(code(.dragTo, "e1"))
    }

    func testUntargetedActionsIgnoreTheElement() throws {
        XCTAssertNil(try DesktopDriver.validate(snapshot(elements: elements), .pressKey, element: "e9", value: nil))
    }

    // MARK: Rendering, as arc-cua's server renders

    func testRenderingKeepsVisibleElementsAndFiltersByQuery() {
        let driver = DesktopDriver()
        var kept = snapshot(elements: elements)
        kept.context["hint"] = ["code": "relaunch_for_accessibility"]
        let all = DriverOperations.render(kept, driver)
        XCTAssertEqual(all["elements"]?.arrayValue?.count, 2, "invisible elements are left out")
        XCTAssertEqual(all["snapshot"], "s1")
        XCTAssertEqual(all["window_id"], 7)
        XCTAssertEqual(all["hint"]?["code"], "relaunch_for_accessibility")
        let byValue = DriverOperations.render(kept, driver, query: "CAT")
        XCTAssertEqual(byValue["elements"]?.arrayValue?.map { $0["id"] }, ["e2"])
        XCTAssertEqual(byValue["snapshot"], "s2")
    }

    func testOutcomesRenderArcFields() throws {
        let driver = DesktopDriver()
        var outcome = DesktopDriver.Outcome(status: "changed", fresh: snapshot(elements: elements), changes: ["AXSheetCreated AXSheet"], elapsedMs: 12.345)
        outcome.settled = SettleReport(reacted: true, timedOut: false, elapsedMs: 101.26)
        outcome.parked = true
        let result = DriverOperations.result(outcome, driver)
        XCTAssertEqual(result.status, "changed")
        XCTAssertEqual(result.structured["status"], "changed")
        XCTAssertEqual(result.structured["elapsed_ms"], 12.3)
        XCTAssertEqual(result.structured["changes"], ["AXSheetCreated AXSheet"])
        XCTAssertEqual(result.structured["settled"]?["elapsed_ms"], 101.3)
        XCTAssertEqual(result.structured["parked"], true)
        XCTAssertNotNil(result.structured["fresh"]?["snapshot"])
        let done = DriverOperations.result(DesktopDriver.Outcome(status: "done", elapsedMs: 1), driver)
        XCTAssertNil(done.structured["fresh"])
        XCTAssertNil(done.structured["parked"])
        XCTAssertNil(done.structured["changes"])
    }

    // MARK: Tool contracts

    func testArcToolsAreServedWithArcSchemas() throws {
        let host = ActionHost(options: .init(supportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                             loadSettings: false, startKillSwitch: false, persistTasks: false))
        HostSetup.install(on: host)
        let required: [String: [String]] = [
            "status": [], "apps": [], "windows": ["pid"], "observe": ["pid"], "act": ["snapshot", "action"], "settle": ["snapshot"],
            "wait": ["snapshot"], "commands": ["pid"], "run_command": ["pid", "path"], "release": [], "screenshot": ["pid"],
            "click_at": ["pid", "x", "y"], "drag": ["pid", "points"], "scroll_at": ["pid", "x", "y"], "press": ["pid", "keys"],
            "type_text": ["pid", "text"],
        ]
        for (name, fields) in required {
            let operation = try XCTUnwrap(host.operations.operation(named: name), name)
            let schema = operation.spec.inputSchema
            XCTAssertEqual(schema["additionalProperties"], false, name)
            XCTAssertEqual(Set(schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []), Set(fields), name)
        }
        let rawInput = ["click_at", "drag", "scroll_at", "press", "type_text"]
        for name in rawInput {
            XCTAssertEqual(host.operations.operation(named: name)?.spec.opClass, .rawInput, name)
            XCTAssertNotNil(host.operations.operation(named: name)?.spec.inputSchema["properties"]?["settle"], name)
        }
        let actions = host.operations.operation(named: "act")?.spec.inputSchema["properties"]?["action"]?["enum"]?.arrayValue?.compactMap(\.stringValue)
        XCTAssertTrue(Set(actions ?? []).isSuperset(of: ["CLICK", "DOUBLE_CLICK", "RIGHT_CLICK", "TYPE_TEXT", "PRESS_KEY", "HOTKEY", "SCROLL",
                                                         "DRAG_TO", "DRAG_BY", "SET_VALUE", "WAIT"]))
    }

    func testEveryOperationHasAClassAndAnObjectSchema() {
        let host = ActionHost(options: .init(supportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                             loadSettings: false, startKillSwitch: false, persistTasks: false))
        HostSetup.install(on: host)
        XCTAssertGreaterThanOrEqual(host.operations.all.count, 50)
        XCTAssertEqual(Set(host.operations.names).count, host.operations.all.count, "names are unique")
        for operation in host.operations.all {
            XCTAssertEqual(operation.spec.inputSchema["type"], "object", operation.spec.name)
        }
        for check in ["app_running", "window_exists", "element_exists", "element_value", "menu_checked", "text_visible", "clipboard_equals",
                      "defaults_equals", "url_matches"] {
            XCTAssertTrue(host.checks.kinds.contains(check), check)
        }
    }

    // MARK: Risk of an action

    func testACoordinateClickIsJudgedByTheControlItPresses() {
        typealias Hit = (role: String, label: String?)
        XCTAssertEqual(DriverOperations.pressedLabel([("AXButton", "Send")] as [Hit]), "Send")
        XCTAssertEqual(DriverOperations.pressedLabel([("AXStaticText", "Send"), ("AXButton", "Send message")] as [Hit]), "Send message",
                       "the text inside a button stands for the button")
        XCTAssertEqual(DriverOperations.pressedLabel([("AXImage", nil), ("AXGroup", nil), ("AXLink", "Buy now")] as [Hit]), "Buy now")
        XCTAssertNil(DriverOperations.pressedLabel([("AXCheckBox", "Send me news"), ("AXGroup", nil), ("AXWindow", "Signup")] as [Hit]))
        XCTAssertNil(DriverOperations.pressedLabel([("AXTextField", "Delete reason"), ("AXWebArea", "Shop")] as [Hit]))
        XCTAssertEqual(DriverOperations.pressedLabel([("AXUnknown", "Delete")] as [Hit]), "Delete", "an unknown control may press something")
        XCTAssertNil(DriverOperations.pressedLabel([] as [Hit]))
    }

    func testOnlyAPressedButtonLinkOrMenuItemCarriesItsLabelsRisk() {
        let subscribe = Element(id: "e1", role: "CheckBox", name: "Subscribe")
        let updates = Element(id: "e2", role: "AXCheckBox", name: "Send me product updates")
        let buy = Element(id: "e3", role: "Button", name: "Buy now")
        let link = Element(id: "e4", role: "Link", name: "Delete account")
        let odd = Element(id: "e5", role: "SomethingNew", name: "Send")
        XCTAssertNil(DriverOperations.triggeredLabel(subscribe, .click))
        XCTAssertNil(DriverOperations.triggeredLabel(updates, .click))
        XCTAssertEqual(DriverOperations.triggeredLabel(buy, .click), "Buy now")
        XCTAssertEqual(DriverOperations.triggeredLabel(link, .doubleClick), "Delete account")
        XCTAssertEqual(DriverOperations.triggeredLabel(odd, .click), "Send", "unknown roles keep their risk")
        XCTAssertNil(DriverOperations.triggeredLabel(buy, .setValue), "only a press triggers")
        XCTAssertNil(DriverOperations.triggeredLabel(nil, .click))
    }

    func testChordsReachPolicy() {
        let host = ActionHost(options: .init(supportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                             loadSettings: false, startKillSwitch: false, persistTasks: false))
        let send = DriverOperations.request("press", .rawInput, Arguments([:]), target: nil, label: nil, chord: try? KeyChord(parsing: "MOD+ENTER"))
        XCTAssertEqual(host.policy.risks(of: send), [.send])
        let buy = DriverOperations.request("act", .act, Arguments([:]), target: nil, label: "Place order", chord: nil)
        XCTAssertEqual(host.policy.risks(of: buy), [.purchase])
    }

    // MARK: Scripting cleanup and checks

    func testTabsCompareWithoutSchemeFragmentOrTrailingSlash() {
        XCTAssertEqual(ScriptingOperations.comparable("https://Example.com/a/#top"), ScriptingOperations.comparable("http://example.com/a"))
        XCTAssertNotEqual(ScriptingOperations.comparable("https://example.com/a"), ScriptingOperations.comparable("https://example.com/b"))
    }

    func testOnlyGoneTabsCountAsClosed() {
        XCTAssertTrue(ScriptingOperations.alreadyGone(HostError(.notFound, "No such tab (it may already be closed)")))
        XCTAssertTrue(ScriptingOperations.alreadyGone(HostError(.notFound, "The browser that tab was opened in has quit")))
        XCTAssertFalse(ScriptingOperations.alreadyGone(HostError(.notFound, "No tab in that window still shows the page it opened with; leaving the tabs alone")))
    }

    func testCheckComparisonsNeedExactlyOneOperator() throws {
        XCTAssertTrue(try MacChecks.compare("Total: 42", Arguments(["contains": "42"])))
        XCTAssertTrue(try MacChecks.compare("Total: 42", Arguments(["regex": "^Total: \\d+$"])))
        XCTAssertFalse(try MacChecks.compare("total", Arguments(["equals": "Total"])))
        XCTAssertTrue(try MacChecks.compare("total", Arguments(["equals": "Total", "case_insensitive": true])))
        XCTAssertThrowsError(try MacChecks.compare("x", Arguments([:])))
        XCTAssertThrowsError(try MacChecks.compare("x", Arguments(["equals": "x", "contains": "x"])))
    }
}
