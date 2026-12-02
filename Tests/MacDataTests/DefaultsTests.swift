import CoreFoundation
import Foundation
import HostKit
import XCTest
@testable import MacData

final class PlistJSONTests: XCTestCase {
    let sample: [String: Any] = [
        "string": "héllo", "int": 42, "negative": -7, "real": 1.5, "wholeReal": 2.0 as Double, "yes": true, "no": false,
        "date": Date(timeIntervalSince1970: 1_700_000_000.25), "data": Data([0, 1, 0xFF]),
        "array": [1, "two", [3.5]] as [Any], "nested": ["inner": ["deep": true]] as [String: Any],
    ]

    func testEveryPlistTypeSurvivesARoundTrip() throws {
        let json = PlistJSON.json(from: sample, preservingRealType: true)
        let back = try PlistJSON.plist(from: json)
        XCTAssertTrue(CFEqual(sample as CFDictionary, back as CFTypeRef), "\(back)")
        // Through JSON text too, as undo records travel.
        let reparsed = try JSONValue.parse(json.jsonString())
        XCTAssertTrue(CFEqual(sample as CFDictionary, try PlistJSON.plist(from: reparsed) as CFTypeRef))
    }

    func testJSONShapes() {
        let json = PlistJSON.json(from: sample)
        XCTAssertEqual(json["yes"], true, "booleans stay booleans, not 1")
        XCTAssertEqual(json["int"], 42)
        XCTAssertEqual(json["wholeReal"], 2, "reads stay plain unless asked to keep the real type")
        XCTAssertEqual(PlistJSON.json(from: sample, preservingRealType: true)["wholeReal"], ["$real": 2])
        XCTAssertEqual(json["data"], ["$data": "AAH/"])
        XCTAssertEqual(json["date"], ["$date": "2023-11-14T22:13:20.250Z"])
    }

    func testIntegersAndRealsAreTypedFromJSON() throws {
        let whole = try XCTUnwrap(PlistJSON.plist(from: 3) as? NSNumber)
        XCTAssertFalse(CFNumberIsFloatType(whole))
        let fraction = try XCTUnwrap(PlistJSON.plist(from: 3.25) as? NSNumber)
        XCTAssertTrue(CFNumberIsFloatType(fraction))
        let tagged = try XCTUnwrap(PlistJSON.plist(from: ["$real": 3]) as? NSNumber)
        XCTAssertTrue(CFNumberIsFloatType(tagged))
        XCTAssertEqual(try PlistJSON.plist(from: ["$date": 0]) as? Date, Date(timeIntervalSince1970: 0))
    }

    func testValuesPlistsCannotHoldAreRefused() {
        XCTAssertHostError(.invalidArguments) { try PlistJSON.plist(from: nil) }
        XCTAssertHostError(.invalidArguments) { try PlistJSON.plist(from: ["a": [1, nil]]) }
        XCTAssertHostError(.invalidArguments) { try PlistJSON.plist(from: ["$data": "not base64!"]) }
    }
}

final class DefaultsTests: XCTestCase {
    let defaults = Defaults()
    var domain = ""

    override func setUp() {
        domain = "com.thirdhand.test.\(UUID().uuidString)"
        let domain = self.domain
        addTeardownBlock {
            let cfDomain = domain as CFString
            let keys = CFPreferencesCopyKeyList(cfDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
            for key in keys { CFPreferencesSetValue(key as CFString, nil, cfDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) }
            CFPreferencesSynchronize(cfDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            try? FileManager.default.removeItem(atPath: PathResolver.home + "/Library/Preferences/\(domain).plist")
        }
    }

    func testWriteReadAndUndoEveryType() async throws {
        let ledger = RecordingLedger()
        let values: [String: JSONValue] = [
            "string": "text", "int": 7, "real": 0.5, "bool": true, "array": [1, "a"], "dict": ["k": ["$data": "AAE="]],
            "date": ["$date": "2026-01-02T03:04:05.000Z"],
        ]
        for (key, value) in values {
            let change = try defaults.write(domain: domain, key: key, value: value, ledger: ledger)
            XCTAssertTrue(change.changed)
            XCTAssertNil(change.oldValue)
            XCTAssertEqual(try defaults.read(domain: domain, key: key), value, key)
        }
        XCTAssertEqual(try defaults.read(domain: domain), values)
        XCTAssertEqual(ledger.entries.count, values.count)
        XCTAssertTrue(ledger.entries.allSatisfy { $0.kind == .defaultsWritten && !$0.cleanupByDefault })

        for entry in ledger.entries.reversed() { _ = try await DataUndo().run(try XCTUnwrap(entry.undo)) }
        XCTAssertEqual(try defaults.read(domain: domain), [:])
    }

    func testOverwriteRestoresTheEarlierValueWithItsType() async throws {
        let ledger = RecordingLedger()
        try defaults.write(domain: domain, key: "size", value: ["$real": 48])
        try defaults.write(domain: domain, key: "size", value: 64, ledger: ledger)
        let undo = try XCTUnwrap(ledger.entries.first?.undo)
        XCTAssertEqual(undo, .restoreDefault(domain: domain, key: "size", oldValue: ["$real": 48]))
        _ = try await DataUndo().run(undo)
        let stored = CFPreferencesCopyValue("size" as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let number = try XCTUnwrap(stored as? NSNumber)
        XCTAssertEqual(number.doubleValue, 48)
        XCTAssertTrue(CFNumberIsFloatType(number), "a real stays a real after undo")
    }

    func testUnchangedWritesRecordNothingAndDeletesAreUndoable() async throws {
        let ledger = RecordingLedger()
        try defaults.write(domain: domain, key: "flag", value: true)
        XCTAssertFalse(try defaults.write(domain: domain, key: "flag", value: true, ledger: ledger).changed)
        XCTAssertTrue(ledger.entries.isEmpty)
        try defaults.delete(domain: domain, key: "flag", ledger: ledger)
        XCTAssertNil(try defaults.read(domain: domain, key: "flag"))
        _ = try await DataUndo().run(try XCTUnwrap(ledger.entries.first?.undo))
        XCTAssertEqual(try defaults.read(domain: domain, key: "flag"), true)
    }

    func testDomainsMustBeNamesNotPaths() throws {
        XCTAssertHostError(.invalidArguments) { try defaults.read(domain: "/etc/thing", key: "k") }
        XCTAssertHostError(.invalidArguments) { try defaults.read(domain: "~/Library/Preferences/x", key: "k") }
        XCTAssertHostError(.invalidArguments) { try defaults.read(domain: "", key: "k") }
        XCTAssertHostError(.invalidArguments) { try defaults.read(domain: domain, key: "") }
        XCTAssertTrue(CFEqual(try Defaults.domain("NSGlobalDomain"), kCFPreferencesAnyApplication))
    }
}
