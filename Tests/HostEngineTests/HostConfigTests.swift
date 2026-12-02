import Foundation
import HostKit
import XCTest
@testable import HostEngine

final class HostConfigTests: XCTestCase {
    var dir: TemporaryDirectory!
    var settingsURL: URL { dir.path("host-settings.json") }

    override func setUp() { dir = TemporaryDirectory("config") }
    override func tearDown() { dir.remove() }

    private func writeSettings(_ value: JSONValue) throws {
        try Data(value.jsonString().utf8).write(to: settingsURL)
    }

    func testCompiledDefaultsAreConservative() {
        let loaded = HostConfigStore(userSettingsURL: settingsURL, preferences: StaticPreferences()).load()
        let config = loaded.config
        XCTAssertEqual(config, HostConfig.defaults)
        XCTAssertFalse(config.tracesEnabled)
        XCTAssertFalse(config.telemetryEnabled)
        XCTAssertFalse(config.killSwitchOnUserInput)
        XCTAssertTrue(config.rawInputToolsEnabled.allows(.local))
        XCTAssertFalse(config.rawInputToolsEnabled.allows(.remote))
        XCTAssertEqual(config.killSwitchHotkey.description, "CTRL+ALT+MOD+PERIOD")
        XCTAssertTrue(loaded.problems.isEmpty)
        XCTAssertEqual(loaded.json["TracesEnabled"]?["source"], "defaults")
    }

    func testLayersApplyInOrder() throws {
        try writeSettings(["ShellEnabled": false, "MaxConcurrentTasks": 3, "TracesEnabled": true])
        let preferences = StaticPreferences(
            ["ShellEnabled": true, "ScriptingEnabled": false, "TracesEnabled": false, "DeniedApps": ["com.example.bank"]],
            forced: ["TracesEnabled", "DeniedApps"]
        )
        let loaded = HostConfigStore(userSettingsURL: settingsURL, preferences: preferences).load()

        // Unforced preferences sit below the user's file.
        XCTAssertFalse(loaded.config.shellEnabled)
        XCTAssertEqual(loaded.sources[.shellEnabled], .user)
        XCTAssertFalse(loaded.config.scriptingEnabled)
        XCTAssertEqual(loaded.sources[.scriptingEnabled], .preferences)
        XCTAssertEqual(loaded.config.maxConcurrentTasks, 3)
        // Forced managed preferences beat the user's file.
        XCTAssertFalse(loaded.config.tracesEnabled)
        XCTAssertTrue(loaded.isLocked(.tracesEnabled))
        XCTAssertEqual(loaded.config.deniedApps, ["com.example.bank"])
        XCTAssertFalse(loaded.isLocked(.shellEnabled))
    }

    func testForcedKeysCannotBeChangedByTheUser() throws {
        let store = HostConfigStore(userSettingsURL: settingsURL, preferences: StaticPreferences(["ShellEnabled": false], forced: ["ShellEnabled"]))
        XCTAssertThrowsError(try store.setUserValue(true, for: .shellEnabled)) { error in
            XCTAssertEqual((error as? HostError)?.code, .configLocked)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsURL.path))

        let updated = try store.setUserValue(false, for: .scriptingEnabled)
        XCTAssertFalse(updated.config.scriptingEnabled)
        XCTAssertEqual(updated.sources[.scriptingEnabled], .user)
        let attributes = try FileManager.default.attributesOfItem(atPath: settingsURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let removed = try store.setUserValue(nil, for: .scriptingEnabled)
        XCTAssertTrue(removed.config.scriptingEnabled)
    }

    func testSettingAnInvalidValueIsRefusedBeforeWriting() {
        let store = HostConfigStore(userSettingsURL: settingsURL, preferences: StaticPreferences())
        XCTAssertThrowsError(try store.setUserValue("lots", for: .maxConcurrentTasks)) { error in
            XCTAssertEqual((error as? HostError)?.code, .invalidArguments)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsURL.path))
    }

    func testBadValuesAreSkippedAndReported() throws {
        try writeSettings(["MaxConcurrentTasks": 0, "ApprovalRequiredRisks": ["send", "bribe"], "Colour": "blue",
                           "KillSwitchHotkey": "PERIOD"])
        let preferences = StaticPreferences(["ShellEnabled": "sure"], forced: ["ShellEnabled"])
        let loaded = HostConfigStore(userSettingsURL: settingsURL, preferences: preferences).load()
        XCTAssertEqual(loaded.config, HostConfig.defaults)
        XCTAssertEqual(loaded.problems.count, 5, "\(loaded.problems)")
        XCTAssertNil(loaded.sources[.shellEnabled], "a bad forced value does not lock the key")
    }

    func testUnreadableSettingsFileFallsBackToDefaults() throws {
        try Data("{not json".utf8).write(to: settingsURL)
        let loaded = HostConfigStore(userSettingsURL: settingsURL, preferences: StaticPreferences()).load()
        XCTAssertEqual(loaded.config, HostConfig.defaults)
        XCTAssertEqual(loaded.problems, ["The settings file is not valid JSON"])
    }

    func testValueShapes() throws {
        var config = HostConfig()
        try ConfigKey.rawInputToolsEnabled.apply(true, to: &config)
        XCTAssertEqual(config.rawInputToolsEnabled, CallerSwitch(true))
        try ConfigKey.rawInputToolsEnabled.apply(["remote": false], to: &config)
        XCTAssertEqual(config.rawInputToolsEnabled, CallerSwitch(local: true, remote: false))
        try ConfigKey.auditExportCommand.apply("logger -t thirdhand", to: &config)
        XCTAssertEqual(config.auditExportCommand, ["/bin/sh", "-c", "logger -t thirdhand"])
        try ConfigKey.auditExportCommand.apply(["/usr/bin/logger", "-t", "x"], to: &config)
        XCTAssertEqual(config.auditExportCommand, ["/usr/bin/logger", "-t", "x"])
        try ConfigKey.killSwitchHotkey.apply("CTRL+SHIFT+ESCAPE", to: &config)
        XCTAssertEqual(config.killSwitchHotkey, KeyChord(key: "ESCAPE", modifiers: [.control, .shift]))
        try ConfigKey.approvalRequiredRisks.apply(["Purchase", "send"], to: &config)
        XCTAssertEqual(config.approvalRequiredRisks, [.purchase, .send])
        try ConfigKey.fileWriteRoots.apply("~/Documents", to: &config)
        XCTAssertEqual(config.fileWriteRoots, [NSHomeDirectory() + "/Documents"])
        try ConfigKey.tracesEnabled.apply(1, to: &config)
        XCTAssertTrue(config.tracesEnabled)
        // Every key reads back as a value it accepts.
        for key in ConfigKey.allCases {
            var copy = HostConfig()
            let value = key.value(in: config)
            if value != .null { XCTAssertNoThrow(try key.apply(value, to: &copy), key.rawValue) }
            XCTAssertEqual(key.value(in: copy), value == .null ? key.value(in: HostConfig()) : value, key.rawValue)
        }
    }

    func testPropertyListValuesFromCFPreferencesAreUnderstood() {
        // What CFPreferencesCopyAppValue hands back from a configuration profile.
        let plist: [String: Any] = ["AllowedApps": NSArray(array: ["com.apple.TextEdit"]), "TracesEnabled": kCFBooleanTrue as Any,
                                    "MaxConcurrentTasks": NSNumber(value: 4)]
        let preferences = StaticPreferences(plist.mapValues { JSONValue(any: $0) }, forced: Set(plist.keys))
        let loaded = HostConfigStore(userSettingsURL: nil, preferences: preferences).load()
        XCTAssertEqual(loaded.config.allowedApps, ["com.apple.TextEdit"])
        XCTAssertTrue(loaded.config.tracesEnabled)
        XCTAssertEqual(loaded.config.maxConcurrentTasks, 4)
    }

    func testManagedPreferencesReadsCFPreferencesWithoutWriting() {
        // A domain nobody uses: reads return nothing and nothing is created.
        let preferences = ManagedPreferences(domain: "com.thirdhand.tests.\(UUID().uuidString)")
        XCTAssertNil(preferences.value(forKey: "ShellEnabled"))
        XCTAssertFalse(preferences.isForced("ShellEnabled"))
    }
}
