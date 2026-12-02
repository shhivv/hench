import AppKit
import Foundation
import HostKit
import XCTest
@testable import MacScripting

/// Live: profiles the installed apps from their bundles. Reads files only; nothing is launched or sent.
final class LiveCapabilitiesTests: XCTestCase {
    static let apps = [
        "com.apple.TextEdit", "com.apple.finder", "com.apple.Safari", "com.apple.mail", "com.apple.Notes", "com.apple.Music",
        "com.apple.iWork.Keynote", "com.apple.iWork.Numbers", "com.apple.iWork.Pages", "com.microsoft.Outlook", "com.microsoft.Word",
    ]

    func testProfilesOfInstalledApps() throws {
        try Live.requireEnabled()
        var profiled = 0
        for bundleID in Self.apps {
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil else {
                Report.note("profile \(bundleID): not installed")
                continue
            }
            let start = Date()
            let profile = try AppCapabilities.profile(bundleID: bundleID)
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            profiled += 1
            let scripting = profile.scripting.map { "\($0.suites.count) suites, \($0.commandCount) commands, \($0.classCount) classes, key classes \($0.keyClasses.prefix(6).joined(separator: "/"))" } ?? "not scriptable\(profile.scriptingError.map { " (\($0))" } ?? "")"
            let intents = profile.appIntents
            Report.note("profile \(profile.name) \(profile.version ?? ""): \(scripting); App Intents \(intents.count) (\(intents.filter(\.discoverable).count) discoverable, \(intents.filter(\.opensApp).count) open the app)\(profile.appIntentsExtensions.isEmpty ? "" : " + extensions \(profile.appIntentsExtensions)"); SiriKit \(profile.siriIntents.count); URL schemes \(profile.urlSchemes.map(\.scheme)); document types \(profile.documentTypes.count); shortcuts \(profile.hasShortcutsActions); channels \(profile.channels); \(elapsed) ms")
            XCTAssertEqual(profile.bundleID?.lowercased(), bundleID.lowercased())
            XCTAssertNoThrow(try JSONValue.encode(profile))
        }
        XCTAssertGreaterThan(profiled, 0)

        let textEdit = try AppCapabilities.profile(bundleID: "com.apple.TextEdit")
        XCTAssertTrue(textEdit.scriptable)
        XCTAssertTrue(textEdit.scripting?.commands.contains("make") ?? false)
        XCTAssertTrue(textEdit.scripting?.keyClasses.contains("document") ?? false)
        XCTAssertTrue(try AppCapabilities.profile(bundleID: "com.apple.finder").scripting?.commands.contains("get") ?? false, "implicit get")
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Notes") != nil {
            let notes = try AppCapabilities.profile(bundleID: "com.apple.Notes")
            XCTAssertEqual(notes.appIntents.filter { $0.source == "app" }.count, 51, "Notes ships 51 actions on macOS 27.2")
        }
    }
}
