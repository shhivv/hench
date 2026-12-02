import AppKit
import ApplicationServices
import HostKit
import MacSystem
import XCTest
@testable import MacInput

/// Foreground input against real apps: these take the front and move the pointer for a moment, so they run
/// only with THIRDHAND_LIVE=1 and THIRDHAND_LIVE_FOREGROUND=1, on a Mac nobody is using.
final class LiveForegroundTests: XCTestCase {
    override func setUpWithError() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["THIRDHAND_LIVE"] == "1" && environment["THIRDHAND_LIVE_FOREGROUND"] == "1",
                          "Set THIRDHAND_LIVE=1 and THIRDHAND_LIVE_FOREGROUND=1 to take the foreground")
        try XCTSkipUnless(AXIsProcessTrusted() && CGPreflightPostEventAccess(), "Foreground tests need Accessibility and event posting")
        try XCTSkipIf(ProtectedProcesses.screenLocked, "The screen is locked")
    }

    func testTypesAndDragsInTextEditThenGivesTheFrontBack() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("thirdhand-macinput-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = folder.appendingPathComponent("notes.txt")
        try Data().write(to: document)

        let textEdit = try LiveApp("TextEdit", document: document)
        defer { textEdit.quit() }
        let (found, info) = try textEdit.window()
        let window = try XCTUnwrap(found)
        let area = try XCTUnwrap(LiveApp.poll(timeout: 5) { LiveApp.find(in: window) { $0.role == kAXTextAreaRole } })
        let target = InputTarget(pid: textEdit.pid, windowID: info.windowID, windowBounds: info.bounds)
        let input = ForegroundInput()
        let recorder = LiveRecorder(target: textEdit.pid)

        let typed = try recorder.act("type in front") { try input.type(target, text: "Typed with the target in front") }
        XCTAssertEqual(typed, ChannelUse(.foregroundInput, "hid.type"))
        XCTAssertEqual(LiveApp.poll(timeout: 3) { area.string(kAXValueAttribute) == "Typed with the target in front" ? true : nil }, true)

        let frame = try XCTUnwrap(area.frame)
        let start = Point(x: frame.x + 4, y: frame.y + 8)
        let end = Point(x: frame.x + 120, y: frame.y + 8)
        try recorder.act("drag across the first line") { try input.drag(target, along: [start, end], modifiers: []) }
        let selected = LiveApp.poll(timeout: 2) { (area.string(kAXSelectedTextAttribute) ?? "").isEmpty ? nil : true }
        XCTAssertEqual(selected, true, "the drag selected nothing")

        try recorder.act("press MOD+A in front") { try input.press(target, chord: KeyChord(parsing: "MOD+A")) }
        XCTAssertEqual(LiveApp.poll(timeout: 2) { area.string(kAXSelectedTextAttribute) == "Typed with the target in front" ? true : nil }, true)
        recorder.report("TextEdit in front")
    }

    func testClicksCalculatorInFrontThenGivesTheFrontBack() throws {
        let calculator = try LiveApp("Calculator")
        defer { calculator.quit() }
        let (found, info) = try calculator.window()
        let window = try XCTUnwrap(found)
        func frame(_ identifier: String) throws -> Rect {
            try XCTUnwrap(LiveApp.find(in: window) { $0.string("AXIdentifier") == identifier }?.frame, "no \(identifier) button")
        }
        func display() -> String? {
            LiveApp.find(in: window) { $0.string(kAXDescriptionAttribute) == "Edit field" }
                .flatMap { AXElement.json($0.value(kAXValueAttribute)) }
                .map { value in value.stringValue ?? value.jsonString() }
        }
        let target = InputTarget(pid: calculator.pid, windowID: info.windowID, windowBounds: info.bounds)
        let input = ForegroundInput()
        let recorder = LiveRecorder(target: calculator.pid)
        for identifier in ["AllClear", "Seven", "Multiply", "Six", "Equals"] {
            let point = try frame(identifier).center
            let use = try recorder.act("click \(identifier) in front") {
                try input.click(target, at: point, button: .left, count: 1, modifiers: [])
            }
            XCTAssertEqual(use, ChannelUse(.foregroundInput, "hid.click"))
        }
        XCTAssertEqual(LiveApp.poll(timeout: 3) { display() == "42" ? true : nil }, true, "Calculator shows \(display() ?? "nothing")")
        let clear = try frame("AllClear").center
        try recorder.act("click AllClear in front") { try input.click(target, at: clear, button: .left, count: 1, modifiers: []) }
        recorder.report("Calculator in front")
    }

    func testRefusesWhileTheUserTypes() throws {
        let calculator = try LiveApp("Calculator")
        defer { calculator.quit() }
        let (_, info) = try calculator.window()
        let input = ForegroundInput(userActivity: UserActivityHook { "the user is typing" })
        let before = UserState.sample()
        XCTAssertThrowsError(try input.press(InputTarget(pid: calculator.pid, windowID: info.windowID), chord: KeyChord(key: "ESCAPE"))) { error in
            XCTAssertEqual((error as? HostError)?.code, .userBusy)
        }
        XCTAssertEqual(UserState.sample().serverFront, before.serverFront)
    }
}
