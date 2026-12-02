import HostKit
import XCTest
@testable import MacAX

final class MenuTests: XCTestCase {
    func testParsesPathsAsArcWritesThem() throws {
        XCTAssertEqual(try MenuPath.parse("File > Export > PDF…"), ["File", "Export", "PDF…"])
        XCTAssertEqual(try MenuPath.parse("  View>Zoom In "), ["View", "Zoom In"])
        XCTAssertEqual(try MenuPath.parse("Edit"), ["Edit"])
        XCTAssertEqual(try MenuPath.parse(.array(["File", " Save As… "])), ["File", "Save As…"])
    }

    func testRejectsEmptyMenuTitles() {
        for bad in ["", "File >", "> Save", "File >> Save"] {
            XCTAssertThrowsError(try MenuPath.parse(bad), bad) { error in
                XCTAssertEqual((error as? HostError)?.code, .invalidArguments)
            }
        }
        XCTAssertThrowsError(try MenuPath.parse(.array([])))
        XCTAssertThrowsError(try MenuPath.parse(.number(3)))
    }

    func testReadsShortcutsAsArcSpellsThem() {
        func text(_ character: String?, _ modifiers: Int?) -> String? {
            MenuShortcut.chord(character: character, modifiers: modifiers).map(MenuShortcut.text)
        }
        XCTAssertEqual(text("S", 0), "MOD+S")
        XCTAssertEqual(text("S", 1), "MOD+SHIFT+S")
        XCTAssertEqual(text("s", 2), "MOD+ALT+S")
        XCTAssertEqual(text(",", 0), "MOD+COMMA")
        XCTAssertEqual(text("\u{F704}", 8), "F1", "bit 8 means no Command")
        XCTAssertEqual(text("\u{08}", 0), "MOD+BACKSPACE")
        XCTAssertEqual(text("\u{F702}", 4 | 8), "CTRL+ARROW_LEFT")
        XCTAssertEqual(text("f", 5), "MOD+CTRL+SHIFT+F")
        XCTAssertNil(text(nil, 0))
        XCTAssertNil(text("", 0))
    }

    func testRoutesOnlyCommandChordsThroughTheMenu() throws {
        XCTAssertEqual(MenuShortcut.bits(for: [.command]), 0)
        XCTAssertEqual(MenuShortcut.bits(for: [.command, .shift]), 1)
        XCTAssertEqual(MenuShortcut.bits(for: [.command, .option, .control]), 6)
        XCTAssertNil(MenuShortcut.bits(for: [.control]))
        XCTAssertEqual(try KeyChord(parsing: "MOD+COMMA").menuCharacter, ",")
        XCTAssertNil(try KeyChord(parsing: "MOD+ENTER").menuCharacter, "special keys are not matched against menus, as in arc")
    }

    func testRendersCommandsAsArcDoes() {
        let command = MenuCommand(path: ["File", "Save As…"], shortcut: KeyChord(key: "S", modifiers: [.command, .shift]), enabled: false, checked: true)
        XCTAssertEqual(command.compact, ["path": "File > Save As…", "shortcut": "MOD+SHIFT+S", "enabled": false, "checked": true])
        XCTAssertEqual(MenuCommand(path: ["Edit", "Copy"], shortcut: nil, enabled: true, checked: false).compact, ["path": "Edit > Copy"])
    }
}
