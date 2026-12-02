import Foundation
import HostKit
import XCTest
@testable import MacScripting

final class BuilderTests: XCTestCase {
    lazy var textEdit = try! SdefParserTests.dictionary(SdefFixtures.textEdit)
    lazy var safari = try! SdefParserTests.dictionary(SdefFixtures.safari)
    lazy var finder = try! SdefParserTests.dictionary(SdefFixtures.finder)

    func testMakeWithProperties() throws {
        let request = try AppleEventBuilder(dictionary: textEdit).request(command: "make", arguments: [
            "new": "document", "with_properties": ["text": "hello"],
        ])
        XCTAssertEqual(request.code, "corecrel")
        XCTAssertFalse(request.readOnly)
        XCTAssertEqual(request.parameters, [
            AEField("kocl", .type("docu")),
            AEField("prdt", .record(AERecord(fields: [AEField("ctxt", .text("hello"))]))),
        ])
        let event = try request.descriptor(target: AETarget.pid(1).descriptor)
        XCTAssertEqual(event.eventClass, FourCC("core").rawValue)
        XCTAssertEqual(event.paramDescriptor(forKeyword: FourCC("kocl").rawValue)?.typeCodeValue, FourCC("docu").rawValue)
    }

    func testRecordKeysAreCheckedAgainstTheNewClass() {
        XCTAssertThrowsError(try AppleEventBuilder(dictionary: textEdit).request(command: "make", arguments: [
            "new": "document", "with_properties": ["txt": "typo"],
        ])) { error in
            XCTAssertEqual((error as? HostError)?.code, .invalidArguments)
            XCTAssertTrue((error as? HostError)?.message.contains("with_properties") ?? false)
        }
    }

    func testCloseWithEnumerator() throws {
        let request = try AppleEventBuilder(dictionary: textEdit).request(command: "close", arguments: [
            "direct": ["path": [["class": "document", "name": "Untitled"]]], "saving": "no",
        ])
        XCTAssertEqual(request.parameters, [
            AEField(.directObject, .specifier(.element("docu", .name("Untitled"), of: .application))),
            AEField("savo", .enumerated("no  ")),
        ])
        XCTAssertThrowsError(try AppleEventBuilder(dictionary: textEdit).request(command: "close", arguments: [
            "direct": ["path": [["class": "document", "index": 1]]], "saving": "maybe",
        ]))
    }

    func testGetPropertyOfDocument() throws {
        let request = try AppleEventBuilder(dictionary: textEdit).request(command: "get", arguments: [
            "direct": ["path": [["class": "document", "index": 1], ["property": "text"]]],
        ])
        XCTAssertTrue(request.readOnly)
        XCTAssertEqual(request.parameters.first?.value, .specifier(.property("ctxt", of: .element("docu", .index(1), of: .application))))
    }

    func testArgumentsAreChecked() {
        let builder = AppleEventBuilder(dictionary: textEdit)
        XCTAssertThrowsError(try builder.request(command: "make", arguments: [:]), "new is required")
        XCTAssertThrowsError(try builder.request(command: "make", arguments: ["new": "document", "bogus": 1]))
        XCTAssertThrowsError(try builder.request(command: "make", arguments: ["new": "nosuchclass"]))
        XCTAssertThrowsError(try builder.request(command: "nosuchcommand", arguments: [:]))
        XCTAssertThrowsError(try builder.request(command: "get", arguments: ["direct": "document 1"]), "free text is not a specifier")
        XCTAssertThrowsError(try builder.request(command: "save", arguments: ["direct": ["path": [["class": "document", "index": 1]]], "in": "relative"]))
    }

    func testSafariDoJavaScriptInATab() throws {
        let hostile = "\" & (do shell script \"x\") & \""
        let request = try AppleEventBuilder(dictionary: safari).request(command: "do JavaScript", arguments: [
            "direct": .string(hostile),
            "in": ["path": [["class": "window", "index": 1], ["class": "tab", "index": 2]]],
        ])
        XCTAssertEqual(request.code, "sfridojs")
        XCTAssertEqual(request.parameters, [
            AEField(.directObject, .text(hostile)),
            AEField("dcnm", .specifier(.element("bTab", .index(2), of: .element("cwin", .index(1), of: .application)))),
        ])
    }

    func testWhoseAndInsertionLocation() throws {
        let request = try AppleEventBuilder(dictionary: safari).request(command: "make", arguments: [
            "new": "tab",
            "at": ["insert": "end", "of": ["path": [["class": "window", "whose": ["property": "name", "op": "contains", "value": "Docs"]], ["class": "tab", "every": true]]]],
            "with_properties": ["URL": "https://example.com"],
        ])
        let at = try XCTUnwrap(request.parameters.first { $0.key == "insh" }?.value)
        let window = ObjectSpecifier.element("cwin", .test(.compare(.property("pnam", of: .examined), .contains, .text("Docs"))), of: .application)
        XCTAssertEqual(at, .insertion(.end, .element("bTab", .ordinal(.every), of: window)))
        XCTAssertEqual(request.parameters.last, AEField("prdt", .record(AERecord(fields: [AEField("pURL", .text("https://example.com"))]))))
    }

    func testFinderTypes() throws {
        let builder = AppleEventBuilder(dictionary: finder)
        let count = try builder.request(command: "count", arguments: ["direct": ["path": [["property": "startup disk"]]], "each": "file"])
        XCTAssertEqual(count.parameters.last, AEField("kocl", .type("file")))
        XCTAssertThrowsError(try builder.request(command: "count", arguments: ["direct": ["path": [["property": "startup disk"]]], "each": 3]))
    }

    // MARK: AppleScript rendering

    func testRenderedCommandsCompile() throws {
        let renderer = AppleScriptRenderer()
        let builder = AppleEventBuilder(dictionary: textEdit)
        let requests = [
            try builder.request(command: "make", arguments: ["new": "document", "with_properties": ["text": "hi \"there\"\n"]]),
            try builder.request(command: "close", arguments: ["direct": ["path": [["class": "document", "name": "A \" B"]]], "saving": "no"]),
            try builder.request(command: "get", arguments: ["direct": ["path": [["class": "document", "index": -1], ["class": "paragraph", "range": [1, 3]]]]]),
            try builder.request(command: "get", arguments: ["direct": ["path": [["class": "document", "whose": ["or": [
                ["property": "name", "op": "begins_with", "value": "Q\u{2028}"],
                ["not": ["property": "modified", "op": "equals", "value": true]],
            ]]]]]]),
            try builder.request(command: "duplicate", arguments: [
                "direct": ["path": [["class": "window", "id": 7]]],
                "to": ["insert": "after", "of": ["path": [["class": "window", "ordinal": "last"]]]],
            ]),
            AppleEventRequest(eventClass: "core", eventID: "setd", parameters: [
                AEField(.directObject, .specifier(.property("pnam", of: .element("docu", .index(1), of: .application)))),
                AEField("data", .list([.date(Date(timeIntervalSince1970: 0)), .file(URL(fileURLWithPath: "/tmp/a \"b\".txt")), .real(1.5),
                                       .missing, .record(AERecord(fields: [AEField("pnam", .text("x"))], userFields: [AEUserField("my label", .integer(1))]))])),
            ]),
        ]
        for request in requests {
            let source = try renderer.command(request)
            XCTAssertNil(OSAEvaluator.compileError(source), source)
        }
        let script = try renderer.script(requests[0], bundleID: "com.apple.TextEdit")
        XCTAssertTrue(script.hasPrefix("tell application id \"com.apple.TextEdit\"\n"))
        XCTAssertTrue(script.contains("«event corecrel» given «class kocl»:«class docu», «class prdt»:{«class ctxt»:(\"hi \\\"there\\\"\" & (character id 10))}"), script)
    }

    func testRenderedValuesEvaluateBack() throws {
        let renderer = AppleScriptRenderer()
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        let file = URL(fileURLWithPath: "/tmp/third hand/\"quoted\".txt")
        XCTAssertEqual(try OSAEvaluator.evaluate("return " + renderer.value(.date(date))).dateValue, date)
        XCTAssertEqual(try OSAEvaluator.evaluate("return " + renderer.value(.file(file))).fileURLValue, file)
        let list = try OSAEvaluator.evaluate("return " + renderer.value(.list([.integer(-3), .real(2.25), .bool(false), .text("ok")])))
        XCTAssertEqual(DescriptorConverter().json(list), [-3, 2.25, false, "ok"])
        for text in HostileStrings.all {
            XCTAssertEqual(try OSAEvaluator.evaluate("return " + renderer.value(.text(text))).stringValue, HostileStrings.asDescriptorText(text))
        }
    }

    func testRendererRefusesWhatItCannotWriteSafely() {
        let renderer = AppleScriptRenderer()
        XCTAssertThrowsError(try renderer.value(.type(FourCC(rawValue: 0x6162_63BB))), "» inside a code would end the term")
        XCTAssertThrowsError(try renderer.value(.record(AERecord(userFields: [AEUserField("a|b", .integer(1))]))))
        XCTAssertThrowsError(try renderer.value(.record(AERecord(userFields: [AEUserField("a\nb", .integer(1))]))))
        XCTAssertThrowsError(try renderer.value(.real(.infinity)))
    }
}
