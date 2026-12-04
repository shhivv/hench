import Foundation
import XCTest
@testable import HenchLink

final class HenchEraseTests: XCTestCase {
    var root: URL!
    let domain = "com.hench.test.erase-\(UUID().uuidString)"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-erase-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        let keys = CFPreferencesCopyKeyList(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
        CFPreferencesSetMultiple(nil, keys as CFArray, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    func testTranscriptsFolderIsNamedAsClaudeCodeNamesIt() {
        let claude = URL(fileURLWithPath: "/Users/a/.claude")
        let folder = HenchErase.transcripts(of: URL(fileURLWithPath: "/Users/a/Library/Application Support/Hench/Link/planner"),
                                           claudeHome: claude)
        XCTAssertEqual(folder.path, "/Users/a/.claude/projects/-Users-a-Library-Application-Support-Hench-Link-planner")
    }

    func testEverythingHenchKeepsIsDeletedAndNothingElse() throws {
        let fm = FileManager.default
        let support = root.appendingPathComponent("Application Support/Hench", isDirectory: true)
        let home = root.appendingPathComponent("Hench", isDirectory: true)
        let claude = root.appendingPathComponent(".claude", isDirectory: true)
        let planner = support.appendingPathComponent("Link/planner", isDirectory: true)
        let transcripts = HenchErase.transcripts(of: planner, claudeHome: claude)
        let otherProject = claude.appendingPathComponent("projects/-Users-a-code-something", isDirectory: true)
        for folder in [planner, home.appendingPathComponent("memory"), transcripts, otherProject] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("main".utf8).write(to: support.appendingPathComponent("Link/main.json"))
        try Data("# Me".utf8).write(to: home.appendingPathComponent("memory/me.md"))
        try Data("{}".utf8).write(to: transcripts.appendingPathComponent("session.jsonl"))
        CFPreferencesSetValue("AllowsiCloudPhones" as CFString, true as CFBoolean, domain as CFString,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)

        let failed = HenchErase.local(support: support, home: home, plannerDirectories: [planner], defaultsDomains: [domain],
                                     claudeHome: claude)

        XCTAssertEqual(failed, [])
        XCTAssertFalse(fm.fileExists(atPath: support.path))
        XCTAssertFalse(fm.fileExists(atPath: home.path))
        XCTAssertFalse(fm.fileExists(atPath: transcripts.path))
        XCTAssertTrue(fm.fileExists(atPath: otherProject.path), "other Claude Code projects are left alone")
        XCTAssertNil(CFPreferencesCopyValue("AllowsiCloudPhones" as CFString, domain as CFString,
                                            kCFPreferencesCurrentUser, kCFPreferencesAnyHost))
    }

    func testARequestedEraseHappensOnceAtTheNextLaunch() throws {
        let fm = FileManager.default
        let support = root.appendingPathComponent("Application Support/Hench", isDirectory: true)
        let home = root.appendingPathComponent("Hench", isDirectory: true)
        try fm.createDirectory(at: support.appendingPathComponent("Link"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let finish = { HenchErase.finishIfRequested(support: support, home: home, plannerDirectories: [], defaultsDomains: [self.domain],
                                                   claudeHome: self.root.appendingPathComponent(".claude")) }

        XCTAssertFalse(finish(), "nothing is erased unless asked")
        XCTAssertTrue(fm.fileExists(atPath: support.path))

        try HenchErase.request(support: support)
        XCTAssertTrue(finish())
        XCTAssertFalse(fm.fileExists(atPath: support.path))
        XCTAssertFalse(fm.fileExists(atPath: home.path))
        XCTAssertFalse(fm.fileExists(atPath: HenchErase.marker(support: support).path), "the request is done with")

        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        XCTAssertFalse(finish(), "and isn't done again")
        XCTAssertTrue(fm.fileExists(atPath: support.path))
    }

    func testKeptDefaultsSurvive() {
        let user = kCFPreferencesCurrentUser, host = kCFPreferencesAnyHost
        CFPreferencesSetValue("TextsFirst" as CFString, false as CFBoolean, domain as CFString, user, host)
        CFPreferencesSetValue("AskedMacOSForScreenRecording" as CFString, "signature" as CFString, domain as CFString, user, host)
        CFPreferencesSynchronize(domain as CFString, user, host)
        let missing = root.appendingPathComponent("missing", isDirectory: true)

        HenchErase.local(support: missing, home: missing, plannerDirectories: [], defaultsDomains: [domain],
                        keepingDefaults: ["AskedMacOSForScreenRecording"], claudeHome: missing)

        XCTAssertNil(CFPreferencesCopyValue("TextsFirst" as CFString, domain as CFString, user, host))
        XCTAssertEqual(CFPreferencesCopyValue("AskedMacOSForScreenRecording" as CFString, domain as CFString, user, host) as? String,
                       "signature", "what Hench noted about macOS stays, as macOS's own records do")
    }

    func testErasingTwiceIsFine() {
        let missing = root.appendingPathComponent("missing", isDirectory: true)
        XCTAssertEqual(HenchErase.local(support: missing, home: missing, plannerDirectories: [missing], defaultsDomains: [domain],
                                       claudeHome: missing), [])
    }

    func testCloudSyncEraseStopsAndErasesTheStore() async throws {
        let store = MemoryCloudStore()
        try await store.eraseAll()
        let erased = await store.erased
        XCTAssertEqual(erased, 1)
    }
}
