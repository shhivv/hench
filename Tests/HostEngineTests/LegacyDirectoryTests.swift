import Foundation
import XCTest
@testable import HostEngine

/// What earlier versions kept under the app's earlier name moves to Hench's once: the state with the planner's
/// transcripts, and the log. Never over what Hench already has, and never while another copy runs.
final class EarlierNameTests: XCTestCase {
    var base: URL!
    var support: URL { base.appendingPathComponent("Application Support/Hench") }
    var earlier: URL { base.appendingPathComponent("Application Support/" + HostPaths.earlierName) }
    var logs: URL { base.appendingPathComponent("Logs/Hench") }
    var claude: URL { base.appendingPathComponent(".claude") }

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("earlier-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: earlier.appendingPathComponent("Link/planner"), withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: earlier.appendingPathComponent("Link/main.json"))
        let transcripts = HostPaths.claudeTranscripts(of: earlier.appendingPathComponent("Link/planner"), claudeHome: claude)
        try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: transcripts.appendingPathComponent("session.jsonl"))
        let earlierLogs = base.appendingPathComponent("Logs/" + HostPaths.earlierName)
        try FileManager.default.createDirectory(at: earlierLogs, withIntermediateDirectories: true)
        try Data("started\n".utf8).write(to: earlierLogs.appendingPathComponent(HostPaths.earlierName.lowercased() + ".log"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func adopt(running: Bool = false) -> [String] {
        HostPaths.adoptEarlierName(support: support, logs: logs, claudeHome: claude, otherCopyRunning: { running })
    }

    func testStateTranscriptsAndLogMoveOnce() throws {
        XCTAssertEqual(adopt().count, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: earlier.path))
        XCTAssertEqual(try String(contentsOf: support.appendingPathComponent("Link/main.json"), encoding: .utf8), "[]")
        let transcripts = HostPaths.claudeTranscripts(of: support.appendingPathComponent("Link/planner"), claudeHome: claude)
        XCTAssertTrue(FileManager.default.fileExists(atPath: transcripts.appendingPathComponent("session.jsonl").path),
                      "the planner's conversation is found under the new folder's name")
        XCTAssertEqual(try String(contentsOf: logs.appendingPathComponent("hench.log"), encoding: .utf8), "started\n")
        XCTAssertEqual(adopt(), [], "only once")
    }

    func testNothingMovesWhileAnotherCopyRunsOrOverWhatHenchHas() throws {
        XCTAssertEqual(adopt(running: true), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: earlier.path))
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        XCTAssertEqual(adopt(), [logs.path], "the state stays where Hench already has its own; the log still moves")
        XCTAssertTrue(FileManager.default.fileExists(atPath: earlier.appendingPathComponent("Link/main.json").path))
    }
}

/// The user's settings under the old bundle ID are copied to the new one once, never over settings Hench has.
final class LegacyPreferencesTests: XCTestCase {
    let legacy = "com.hench.test.legacy-\(UUID().uuidString)"
    let older = "com.hench.test.older-\(UUID().uuidString)"
    let current = "com.hench.test.current-\(UUID().uuidString)"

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

    func testRetiredSettingsAreDeletedFromHenchDomainOnly() {
        for domain in [legacy, current] {
            CFPreferencesSetValue("ArcDriver" as CFString, "arc-cua" as CFString, domain as CFString,
                                  kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        CFPreferencesSetValue("TextsFirst" as CFString, false as CFBoolean, current as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        XCTAssertEqual(HostPaths.forgetRetiredPreferences(in: current), 1)
        XCTAssertNil(value("ArcDriver", in: current))
        XCTAssertEqual(value("TextsFirst", in: current) as? Bool, false, "settings in use stay")
        XCTAssertEqual(value("ArcDriver", in: legacy) as? String, "arc-cua", "the old domain is left as it was")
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
