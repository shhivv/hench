import XCTest
@testable import HostKit

final class JSONValueTests: XCTestCase {
    func testRoundTripKeepsIntegersWhole() throws {
        let value: JSONValue = ["pid": 412, "scale": 2.5, "ok": true, "name": "Finder", "tags": ["a", nil]]
        let text = value.jsonString()
        XCTAssertEqual(text, #"{"name":"Finder","ok":true,"pid":412,"scale":2.5,"tags":["a",null]}"#)
        XCTAssertEqual(try JSONValue.parse(text), value)
    }

    func testBooleansStayBooleans() throws {
        XCTAssertEqual(try JSONValue.parse("[true, 1]"), [true, 1])
        XCTAssertEqual(JSONValue(any: NSNumber(value: true)), true)
        XCTAssertEqual(JSONValue(any: NSNumber(value: 1)), 1)
    }

    func testArgumentsRejectWrongTypes() {
        let args = Arguments(["pid": "12", "x": 3])
        XCTAssertThrowsError(try args.int("pid")) { error in
            XCTAssertEqual((error as? HostError)?.code, .invalidArguments)
        }
        XCTAssertEqual(try args.double("x"), 3)
        XCTAssertEqual(try args.strings("x".isEmpty ? "" : "missing"), [])
    }
}

final class KeyChordTests: XCTestCase {
    func testParsesArcSyntax() throws {
        let chord = try KeyChord(parsing: "MOD+SHIFT+S")
        XCTAssertEqual(chord.key, "S")
        XCTAssertEqual(chord.modifiers, [.command, .shift])
        XCTAssertEqual(chord.keyCode, 1)
        XCTAssertEqual(chord.description, "SHIFT+MOD+S")
    }

    func testAcceptsLoneKeysAndAliases() throws {
        XCTAssertEqual(try KeyChord(parsing: "ENTER").keyCode, 36)
        XCTAssertEqual(try KeyChord(parsing: "return").key, "ENTER")
        XCTAssertEqual(try KeyChord(parsing: "cmd+,").key, "COMMA")
        XCTAssertEqual(try KeyChord(parsing: "F12").keyCode, 111)
    }

    func testRejectsUnknownKeysAndRepeats() {
        XCTAssertThrowsError(try KeyChord(parsing: "MOD+MOD+S"))
        XCTAssertThrowsError(try KeyChord(parsing: "HYPER+S"))
        XCTAssertThrowsError(try KeyChord(parsing: "MOD+NOPE"))
    }
}

final class SelectorTests: XCTestCase {
    let elements = [
        Element(id: "ax_1", role: "AXSheet", name: "Save"),
        Element(id: "ax_2", role: "AXButton", name: "Save", parentID: "ax_1"),
        Element(id: "ax_3", role: "AXButton", name: "Cancel", parentID: "ax_1"),
        Element(id: "ax_4", role: "AXButton", name: "Save draft"),
        Element(id: "ax_5", role: "AXTextField", name: "Name", value: "Report.txt", metadata: ["identifier": "name-field"]),
    ]

    func testMatchesRoleWithOrWithoutPrefix() {
        XCTAssertEqual(ElementSelector(role: "Button", name: "save").select(in: elements).map(\.id), ["ax_2"])
        XCTAssertEqual(ElementSelector(role: "AXButton", nameContains: "save").select(in: elements).map(\.id), ["ax_2", "ax_4"])
    }

    func testWithinAndIndex() {
        let inSheet = ElementSelector(role: "button", within: ElementSelector(role: "sheet"))
        XCTAssertEqual(inSheet.select(in: elements).map(\.id), ["ax_2", "ax_3"])
        var second = inSheet
        second.index = 1
        XCTAssertEqual(second.select(in: elements).map(\.id), ["ax_3"])
    }

    func testValueAndIdentifier() {
        XCTAssertEqual(ElementSelector(valueContains: "report").select(in: elements).map(\.id), ["ax_5"])
        XCTAssertEqual(ElementSelector(identifier: "name-field").select(in: elements).map(\.id), ["ax_5"])
    }

    func testDecodesSnakeCase() throws {
        let selector = try JSONValue.parse(#"{"role":"button","name_contains":"Save","within":{"role":"sheet"}}"#).decode(ElementSelector.self)
        XCTAssertEqual(selector.nameContains, "Save")
        XCTAssertEqual(selector.within?.selector.role, "sheet")
    }
}

final class RiskTests: XCTestCase {
    func testWholeWordsOnly() {
        XCTAssertEqual(RiskCategory.of(label: "Send Message"), [.send])
        XCTAssertEqual(RiskCategory.of(label: "Sender"), [])
        XCTAssertEqual(RiskCategory.of(label: "Empty Trash…"), [.delete])
        XCTAssertEqual(RiskCategory.of(label: "Close and delete"), [.close, .delete])
        for checkout in ["Buy now", "Complete purchase", "Confirm order", "Register domain", "Renew", "Upgrade plan",
                         "Start free trial", "Add funds", "Pay $12.00"] {
            XCTAssertEqual(RiskCategory.of(label: checkout), [.purchase], checkout)
        }
        XCTAssertEqual(RiskCategory.of(label: "Search domains"), [], "looking isn't buying")
    }

    func testRedactsLongestFirst() {
        let value: JSONValue = ["text": "pw hunter2 and hunter", "list": ["hunter2"]]
        let redacted = Redaction.redact(value, secrets: ["hunter", "hunter2"])
        XCTAssertEqual(redacted, ["text": "pw [secret] and [secret]", "list": ["[secret]"]])
    }
}

final class TaskSpecTests: XCTestCase {
    func testDecodesDefaultsAndFindsProblems() throws {
        let spec = try JSONValue.parse(#"""
        {"goal":"Export the report","inputs":{"pw":"x"},"secret_inputs":["pw","missing"],
         "steps":[{"id":"a","op":"app_open","args":{"app":"TextEdit"}},{"id":"a","op":""}],
         "verification":[{"kind":"file_exists","args":{"path":"/tmp/r.pdf"}}]}
        """#).decode(TaskSpec.self)
        XCTAssertEqual(spec.maxActions, 50)
        XCTAssertEqual(spec.cleanup, .restore)
        XCTAssertEqual(spec.steps[0].onFailure, .stop)
        XCTAssertEqual(spec.problems(), [
            "secret_inputs names missing, which is not an input",
            "steps[1].op must not be empty",
            "steps[1].id a is used twice",
        ])
    }

    func testElementGuardIgnoresBounds() {
        var element = Element(id: "ax_2", role: "AXButton", name: "OK", bounds: Rect(x: 0, y: 0, width: 10, height: 10))
        let before = element.semanticGuard
        element.bounds = Rect(x: 50, y: 50, width: 10, height: 10)
        XCTAssertEqual(element.semanticGuard, before)
        element.name = "Cancel"
        XCTAssertNotEqual(element.semanticGuard, before)
    }

    func testLedgerUndoCodable() throws {
        let entry = LedgerEntry(kind: .fileModified, subject: ["path": "/tmp/a"], undo: .restoreFile(path: "/tmp/a", backup: "/tmp/b"), cleanupByDefault: false)
        let decoded = try JSONValue.encode(entry).decode(LedgerEntry.self)
        XCTAssertEqual(decoded, entry)
    }
}

final class SelectorRoleTests: XCTestCase {
    func testRolesMatchWithOrWithoutThePrefix() {
        let plain = Element(id: "e1", role: "Button", name: "OK")
        let prefixed = Element(id: "e2", role: "AXButton", subrole: "AXCloseButton", name: "OK")
        for role in ["Button", "AXButton", "button", "axbutton"] {
            XCTAssertTrue(ElementSelector(role: role).matches(plain), role)
            XCTAssertTrue(ElementSelector(role: role).matches(prefixed), role)
        }
        XCTAssertTrue(ElementSelector(subrole: "CloseButton").matches(prefixed))
        XCTAssertFalse(ElementSelector(role: "AXCheckBox").matches(plain))
    }
}
