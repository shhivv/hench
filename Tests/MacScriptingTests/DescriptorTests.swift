import Foundation
import HostKit
import XCTest
@testable import MacScripting

final class DescriptorTests: XCTestCase {
    let converter = DescriptorConverter()
    let parser = SpecifierParser()

    func testFourCharacterCodes() throws {
        // A literal argument would pick the literal initializer, so parse through a variable.
        func code(_ text: String) -> FourCC? { FourCC(text) }
        XCTAssertEqual(code("ID  ")?.string, "ID  ")
        XCTAssertEqual(code("docu")?.rawValue, 0x646F_6375)
        XCTAssertEqual(code("0x646F6375"), code("docu"))
        XCTAssertNil(code("toolong"))
        XCTAssertNil(code("abc"))
        let split = try XCTUnwrap(FourCC.eventCode("corecrel"))
        XCTAssertEqual(split.eventClass.string, "core")
        XCTAssertEqual(split.eventID.string, "crel")
        // Mac Roman bytes outside ASCII survive the round trip.
        let bullet = try XCTUnwrap(code("•abc"))
        XCTAssertEqual(bullet.bytes.first, 0xA5)
        XCTAssertEqual(bullet.string, "•abc")
        XCTAssertFalse(bullet.isPlainASCII)
    }

    func testScalarsRoundTrip() throws {
        XCTAssertEqual(converter.json(try AEValue.text("héllo ✓").descriptor()), "héllo ✓")
        XCTAssertEqual(converter.json(try AEValue.integer(42).descriptor()), 42)
        XCTAssertEqual(converter.json(try AEValue.integer(-7).descriptor()), -7)
        XCTAssertEqual(converter.json(try AEValue.integer(5_000_000_000).descriptor()), 5_000_000_000)
        XCTAssertEqual(converter.json(try AEValue.real(2.5).descriptor()), 2.5)
        XCTAssertEqual(converter.json(try AEValue.bool(true).descriptor()), true)
        XCTAssertEqual(converter.json(try AEValue.bool(false).descriptor()), false)
        XCTAssertEqual(converter.json(try AEValue.missing.descriptor()), .null)
        XCTAssertEqual(converter.json(try AEValue.null.descriptor()), .null)
        XCTAssertThrowsError(try AEValue.real(.nan).descriptor())
    }

    func testDatesAndFiles() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)  // 2026-01-01T00:00:00Z
        XCTAssertEqual(converter.json(try AEValue.date(date).descriptor()), "2026-01-01T00:00:00Z")
        let url = URL(fileURLWithPath: "/tmp/third hand/ä.txt")
        XCTAssertEqual(converter.json(try AEValue.file(url).descriptor()), .string(url.absoluteString))
        XCTAssertThrowsError(try AEValue.file(URL(string: "https://example.com")!).descriptor())
    }

    func testTypesAndEnumeratorsAreNamed() throws {
        XCTAssertEqual(converter.json(try AEValue.type("docu").descriptor()), "document")
        XCTAssertEqual(converter.json(try AEValue.type("zzzz").descriptor()), "«class zzzz»")
        XCTAssertEqual(converter.json(try AEValue.enumerated("no  ").descriptor()), "no")
        XCTAssertEqual(converter.json(try AEValue.enumerated("qqqq").descriptor()), "«constant qqqq»")
    }

    func testListsAndRecords() throws {
        let value = AEValue.list([
            .integer(1), .text("two"),
            .record(AERecord(fields: [AEField("pnam", .text("Doc")), AEField("pidx", .integer(3)), AEField("zzzz", .bool(true))],
                             userFields: [AEUserField("my label", .real(1.5))])),
            .list([]),
        ])
        let json = converter.json(try value.descriptor())
        XCTAssertEqual(json, [1, "two", ["name": "Doc", "index": 3, "«property zzzz»": true, "my label": 1.5], []])
    }

    func testUntypedJSONBecomesValues() throws {
        XCTAssertEqual(try parser.value(["a", 1, 2.5, true, nil]), .list([.text("a"), .integer(1), .real(2.5), .bool(true), .missing]))
        XCTAssertEqual(try parser.value(["name": "x", "nickname": 2]),
                       .record(AERecord(fields: [AEField("pnam", .text("x"))], userFields: [AEUserField("nickname", .integer(2))])))
        XCTAssertEqual(try parser.value(["$date": "2026-01-01T00:00:00Z"]), .date(Date(timeIntervalSince1970: 1_767_225_600)))
        XCTAssertEqual(try parser.value(["$file": "/tmp/x"]), .file(URL(fileURLWithPath: "/tmp/x")))
        XCTAssertEqual(try parser.value(["$class": "document"]), .type("docu"))
        XCTAssertEqual(try parser.value(["$enum": "no"]), .enumerated("no  "))
        XCTAssertThrowsError(try parser.value(["$file": "relative/path"]))
        XCTAssertThrowsError(try parser.value(["bogus": 1], recordClass: "docu"), "a known class makes record keys strict")
    }

    func testDescriptorJSONRoundTrip() throws {
        let original: JSONValue = [1, "two", ["name": "Doc", "nickname": "N"], [true, false], 3.25]
        let back = converter.json(try parser.value(original).descriptor())
        XCTAssertEqual(back, original)
    }

    // MARK: Object specifiers

    func testSpecifierFromJSONPath() throws {
        let specifier = try parser.specifier(["path": [["class": "window", "index": 1], ["class": "document", "name": "Notes"], ["property": "text"]]])
        XCTAssertEqual(specifier, .property("ctxt", of: .element("docu", .name("Notes"), of: .element("cwin", .index(1), of: .application))))
        let descriptor = try specifier.descriptor()
        XCTAssertEqual(Descriptors.type(descriptor), .objectSpecifier)
        XCTAssertEqual(converter.json(descriptor)["specifier"], "text of document \"Notes\" of window 1")
    }

    func testSpecifierRoundTripsThroughDescriptor() throws {
        let paths: [JSONValue] = [
            [["class": "document", "index": 1]],
            [["class": "document", "index": -1], ["property": "name"]],
            [["class": "window", "id": 4012], ["class": "document", "every": true]],
            [["class": "document", "ordinal": "last"]],
            [["class": "document", "index": 1], ["class": "paragraph", "range": [2, 5]]],
            [["class": "document", "whose": ["property": "name", "op": "contains", "value": "Report"]]],
            [["class": "document", "whose": ["and": [
                ["property": "name", "op": "begins_with", "value": "Q"],
                ["not": ["property": "modified", "op": "equals", "value": true]],
            ]]]],
            [["class": "«class bTab»", "index": 2]],
        ]
        for path in paths {
            let specifier = try parser.specifier(["path": path])
            let decoded = try XCTUnwrap(converter.specifier(try specifier.descriptor()))
            XCTAssertEqual(decoded, .specifier(specifier), "\(path)")
            XCTAssertEqual(converter.specifierJSON(decoded)["path"], path, "\(path)")
        }
    }

    func testSpecifierText() throws {
        func text(_ path: JSONValue) throws -> String? {
            converter.specifierJSON(.specifier(try parser.specifier(["path": path])))["specifier"]?.stringValue
        }
        XCTAssertEqual(try text([["class": "document", "every": true]]), "every document")
        XCTAssertEqual(try text([["class": "document", "ordinal": "any"]]), "some document")
        XCTAssertEqual(try text([["class": "window", "index": 1], ["class": "paragraph", "range": [1, 3]]]), "paragraphs 1 thru 3 of window 1")
        XCTAssertEqual(try text([["class": "document", "whose": ["property": "name", "op": "contains", "value": "a\"b"]]]),
                       "every document whose name contains \"a\\\"b\"")
    }

    func testInsertionLocation() throws {
        let value = try parser.value(["insert": "end", "of": ["path": [["class": "window", "index": 1], ["class": "document", "every": true]]]])
        let json = converter.json(try value.descriptor())
        XCTAssertEqual(json["insert"], "end")
        XCTAssertEqual(json["specifier"], "end of every document of window 1")
    }

    func testBadPathsFail() {
        XCTAssertThrowsError(try parser.specifier(["path": [["class": "document"]]]), "a step must say which element")
        XCTAssertThrowsError(try parser.specifier(["path": [["class": "document", "index": 1, "name": "x"]]]))
        XCTAssertThrowsError(try parser.specifier(["path": [["class": "document", "index": 0]]]))
        XCTAssertThrowsError(try parser.specifier(["path": [["class": "nosuchclass", "index": 1]]]))
        XCTAssertThrowsError(try parser.specifier(["path": [["property": "nosuchproperty"]]]))
        XCTAssertThrowsError(try parser.specifier(["path": [["class": "document", "index": 1, "extra": 1]]]))
        XCTAssertThrowsError(try parser.specifier("document 1"), "free text is not a specifier")
    }
}
