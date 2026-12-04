import Foundation
import XCTest
@testable import HostEngine

/// The app was called Third Hand; its state moves to Aero once, and never over state Aero already has.
final class LegacyDirectoryTests: XCTestCase {
    var base: URL!
    var aero: URL { base.appendingPathComponent("Aero") }
    var legacy: URL { base.appendingPathComponent("Third Hand") }

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: legacy.appendingPathComponent("Host"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacy.appendingPathComponent("audit"), withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: legacy.appendingPathComponent("threads.json"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    func testStateMovesOnceAndTheDeadSocketDirectoryGoes() {
        XCTAssertTrue(HostPaths.adoptLegacyDirectory(in: aero, oldCopyRunning: { false }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: aero.appendingPathComponent("threads.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: aero.appendingPathComponent("audit").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: aero.appendingPathComponent("Host").path))
        XCTAssertFalse(HostPaths.adoptLegacyDirectory(in: aero, oldCopyRunning: { false }), "only once")
    }

    func testNothingMovesWhileTheOldAppRunsOrOverExistingState() throws {
        XCTAssertFalse(HostPaths.adoptLegacyDirectory(in: aero, oldCopyRunning: { true }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
        try FileManager.default.createDirectory(at: aero, withIntermediateDirectories: true)
        XCTAssertFalse(HostPaths.adoptLegacyDirectory(in: aero, oldCopyRunning: { false }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("threads.json").path))
    }
}

/// The user's settings under the old bundle ID are copied to the new one once, never over settings Aero has.
final class LegacyPreferencesTests: XCTestCase {
    let legacy = "com.aero.test.legacy-\(UUID().uuidString)"
    let older = "com.aero.test.older-\(UUID().uuidString)"
    let current = "com.aero.test.current-\(UUID().uuidString)"

    override func tearDown() {
        for domain in [legacy, older, current] {
            let keys = CFPreferencesCopyKeyList(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
            CFPreferencesSetMultiple(nil, keys as CFArray, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
    }

    func value(_ key: String, in domain: String) -> Any? {
        CFPreferencesCopyValue(key as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    func testSettingsAreCopiedOnceAndTheOldOnesStay() {
        CFPreferencesSetValue("DebugGrounding" as CFString, true as CFBoolean, legacy as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSetValue("ChatGPTHostID" as CFString, "urn:test" as CFString, legacy as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        XCTAssertEqual(HostPaths.adoptLegacyPreferences(from: [legacy, older], to: current), 2)
        XCTAssertEqual(value("ChatGPTHostID", in: current) as? String, "urn:test")
        XCTAssertEqual(value("DebugGrounding", in: current) as? Bool, true)
        XCTAssertEqual(value("ChatGPTHostID", in: legacy) as? String, "urn:test", "the old domain is left as it was")

        CFPreferencesSetValue("ChatGPTHostID" as CFString, "urn:changed" as CFString, legacy as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        XCTAssertEqual(HostPaths.adoptLegacyPreferences(from: [legacy, older], to: current), 0, "Hench's own settings are never overwritten")
        XCTAssertEqual(value("ChatGPTHostID", in: current) as? String, "urn:test")
    }

    func testTheNewestEarlierDomainWithSettingsIsCopied() {
        CFPreferencesSetValue("ChatGPTHostID" as CFString, "urn:older" as CFString, older as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        XCTAssertEqual(HostPaths.adoptLegacyPreferences(from: [legacy, older], to: current), 1, "an empty newer domain is skipped")
        XCTAssertEqual(value("ChatGPTHostID", in: current) as? String, "urn:older")
    }

    func testRetiredSettingsAreDeletedFromAerosDomainOnly() {
        for domain in [legacy, current] {
            CFPreferencesSetValue("AeroRelayURL" as CFString, "wss://relay.example.com" as CFString, domain as CFString,
                                  kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        CFPreferencesSetValue("TextsFirst" as CFString, false as CFBoolean, current as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        XCTAssertEqual(HostPaths.forgetRetiredPreferences(in: current), 1)
        XCTAssertNil(value("AeroRelayURL", in: current))
        XCTAssertEqual(value("TextsFirst", in: current) as? Bool, false, "settings in use stay")
        XCTAssertEqual(value("AeroRelayURL", in: legacy) as? String, "wss://relay.example.com", "the old domain is left as it was")
        XCTAssertEqual(HostPaths.forgetRetiredPreferences(in: current), 0)
    }

    func testSettingsComeFromTheNewestEarlierDomainOnly() {
        CFPreferencesSetValue("ChatGPTHostID" as CFString, "urn:newer" as CFString, legacy as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSetValue("DebugGrounding" as CFString, true as CFBoolean, older as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        XCTAssertEqual(HostPaths.adoptLegacyPreferences(from: [legacy, older], to: current), 1)
        XCTAssertEqual(value("ChatGPTHostID", in: current) as? String, "urn:newer")
        XCTAssertNil(value("DebugGrounding", in: current), "older domains are not merged in")
    }
}
