import AppKit
import ApplicationServices
import HostKit
import MacSystem
import XCTest
@testable import MacInput

/// Background input against real apps the tests start themselves. Run with THIRDHAND_LIVE=1.
final class LiveBackgroundTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["THIRDHAND_LIVE"] == "1", "Set THIRDHAND_LIVE=1 to drive real apps")
        try XCTSkipUnless(AXIsProcessTrusted(), "Live tests need Accessibility")
        try XCTSkipIf(ProtectedProcesses.screenLocked, "The screen is locked: accessibility hides window contents, so nothing can be checked")
    }

    func testTypesIntoTextEditInTheBackground() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("thirdhand-macinput-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = folder.appendingPathComponent("notes.txt")
        try Data().write(to: document)

        let textEdit = try LiveApp("TextEdit", document: document)
        defer { textEdit.quit() }
        let (found, info) = try textEdit.window()
        let window = try XCTUnwrap(found, "accessibility shows no window")
        let area = try XCTUnwrap(LiveApp.poll(timeout: 5) { LiveApp.find(in: window) { $0.role == kAXTextAreaRole } }, "no text area")
        let target = InputTarget(pid: textEdit.pid, windowID: info.windowID, windowBounds: info.bounds)
        let input = BackgroundInput()
        let recorder = LiveRecorder(target: textEdit.pid)
        /// Reads the text area with a separate accessibility call until it shows `expected`.
        func waitFor(_ expected: String, _ label: String) {
            let started = HostClock.nowMs()
            let seen = LiveApp.poll(timeout: 3) { area.string(kAXValueAttribute) == expected ? true : nil }
            XCTAssertEqual(area.string(kAXValueAttribute), expected, label)
            if seen != nil { recorder.timings.append(("\(label): until the text area shows it", HostClock.elapsedMs(since: started))) }
        }

        let typed = try recorder.act("type 19 characters") { try input.type(target, text: "Hello from the host") }
        XCTAssertEqual(typed, ChannelUse(.processInput, "skylight.type"))
        waitFor("Hello from the host", "type")

        let selectAll = try recorder.act("press MOD+A") { try input.press(target, chord: KeyChord(parsing: "MOD+A")) }
        XCTAssertEqual(selectAll.tier, .accessibility, "MOD+A goes through accessibility, as arc-cua's does")
        recorder.notes.append("MOD+A went through \(selectAll.mechanism)")
        try recorder.act("type over the selection") { try input.type(target, text: "Typed over it") }
        waitFor("Typed over it", "type over")

        let backspace = try recorder.act("press BACKSPACE") { try input.press(target, chord: KeyChord(parsing: "BACKSPACE")) }
        XCTAssertEqual(backspace.mechanism, "skylight.key")
        waitFor("Typed over i", "backspace")

        XCTAssertEqual(input.activation.drainReports(), [], "TextEdit should not activate itself")
        recorder.report("TextEdit")
    }

    func testClicksCalculatorButtonsByCoordinate() throws {
        let calculator = try LiveApp("Calculator")
        defer { calculator.quit() }
        let (found, info) = try calculator.window()
        let window = try XCTUnwrap(found, "accessibility shows no window")
        func button(_ names: [String]) throws -> AXElement {
            try XCTUnwrap(LiveApp.find(in: window) { element in
                guard element.role == kAXButtonRole else { return false }
                let labels = [element.title, element.string(kAXDescriptionAttribute), element.string("AXIdentifier")].compactMap { $0 }
                return labels.contains { label in names.contains { $0.caseInsensitiveCompare(label) == .orderedSame } }
            }, "no \(names[0]) button")
        }
        /// The result, read with a separate accessibility call: arc-cua's benchmark finds the "Edit field" on the
        /// scroll area, macOS 27 on the text inside it.
        func display() -> String? {
            guard let field = LiveApp.find(in: window, where: { $0.string(kAXDescriptionAttribute) == "Edit field" }) else { return nil }
            let value = AXElement.json(field.value(kAXValueAttribute)) ?? field.children.lazy.compactMap { AXElement.json($0.value(kAXValueAttribute)) }.first
            let text: String?
            switch value {
            case .string(let string): text = string
            case .number(let number): text = number.rounded() == number ? String(Int(number)) : String(number)
            default: text = nil
            }
            return text?.trimmingCharacters(in: CharacterSet(charactersIn: "\u{200E}\u{200F}").union(.whitespaces))
        }

        let target = InputTarget(pid: calculator.pid, windowID: info.windowID, windowBounds: info.bounds)
        let input = BackgroundInput()
        let recorder = LiveRecorder(target: calculator.pid)
        let keys: [(String, [String])] = [
            ("clear", ["All Clear", "Clear", "AC", "C"]), ("7", ["7"]), ("multiply", ["Multiply", "×", "*"]),
            ("6", ["6"]), ("equals", ["Equals", "="]),
        ]
        for (label, names) in keys {
            let frame = try XCTUnwrap(try button(names).frame, "\(label) has no frame")
            let use = try recorder.act("click \(label)") {
                try input.click(target, at: frame.center, button: .left, count: 1, modifiers: [])
            }
            XCTAssertEqual(use, ChannelUse(.processInput, "skylight.click"))
        }
        XCTAssertEqual(LiveApp.poll(timeout: 3) { display() == "42" ? true : nil }, true, "Calculator shows \(display() ?? "nothing")")
        XCTAssertEqual(input.activation.drainReports(), [], "Calculator should not activate itself")
        // Calculator keeps its display between launches, in the user's own Calculator too: leave it at 0.
        let clear = try XCTUnwrap(try button(["All Clear", "Clear", "AC"]).frame)
        try recorder.act("click clear again") { try input.click(target, at: clear.center, button: .left, count: 1, modifiers: []) }
        XCTAssertEqual(LiveApp.poll(timeout: 2) { display() == "0" ? true : nil }, true, "Calculator shows \(display() ?? "nothing")")
        recorder.report("Calculator")
    }
}
