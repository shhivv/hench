import AppKit
import Foundation
import HostKit
import MacSystem
import XCTest
@testable import MacScripting

/// Live: the user's browsers are never sent an event. Their consent is read silently; tab work runs against
/// a Chrome instance of the test's own, with a throwaway profile, addressed by pid.
final class LiveBrowserTests: XCTestCase {
    func testConsentStatusOfTheUsersBrowsers() throws {
        try Live.requireEnabled()
        for browser in Browser.allCases {
            let status = AutomationConsent.status(for: .bundleID(browser.bundleID))
            Report.note("\(browser.name) automation consent (silent check): \(status.rawValue)")
        }
    }

    /// Without consent, Safari calls fail before any event is sent, so no prompt can appear.
    func testSafariWithoutConsentFailsBeforeSending() async throws {
        try Live.requireEnabled()
        let status = AutomationConsent.status(for: .bundleID(Browser.safari.bundleID))
        try XCTSkipIf(status == .granted, "Safari consent is granted; this test only covers the refusal and never drives the user's Safari")
        do {
            _ = try await SafariJS().run("1", timeout: 5)
            XCTFail("expected a refusal")
        } catch let error as HostError {
            XCTAssertTrue([.consentRequired, .appNotRunning].contains(error.code), "\(error)")
            Report.note("SafariJS with Safari consent \(status.rawValue): \(error.code.rawValue), nothing sent")
        }
        do {
            _ = try await BrowserTabs().windows(.safari, timeout: 5)
            XCTFail("expected a refusal")
        } catch let error as HostError {
            XCTAssertTrue([.consentRequired, .appNotRunning].contains(error.code), "\(error)")
        }
    }

    func testChromeTabsInOwnInstance() async throws {
        try Live.requireEnabled()
        try XCTSkipIf(NSWorkspace.shared.urlForApplication(withBundleIdentifier: Browser.chrome.bundleID) == nil, "Chrome is not installed")
        let profile = FileManager.default.temporaryDirectory.appendingPathComponent("thirdhand-chrome-\(UUID().uuidString)")
        let users = Set(RunningApps.running(bundleID: Browser.chrome.bundleID).map(\.processIdentifier))
        let pid = try Live.launchOwnInstance("Google Chrome", bundleID: Browser.chrome.bundleID, arguments: [
            "--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", "--disable-sync",
        ])
        Report.note("Chrome: own instance pid \(pid) with a throwaway profile; the user's instances \(users.sorted()) are not sent anything")
        do {
            try Live.requireConsent(pid, "Google Chrome (own instance)")
            try await exerciseChrome(pid)
        } catch {
            await quitChrome(pid, profile)
            throw error
        }
        await quitChrome(pid, profile)
        XCTAssertEqual(Set(RunningApps.running(bundleID: Browser.chrome.bundleID).map(\.processIdentifier)), users, "the user's Chrome is untouched")
    }

    func exerciseChrome(_ pid: pid_t) async throws {
        let ledger = RecordingLedger()
        let tabs = BrowserTabs(ledger: ledger, instance: pid)
        var windows: [BrowserWindow] = []
        for _ in 0..<50 {
            windows = try await tabs.windows(.chrome)
            if !windows.isEmpty { break }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        let before = try XCTUnwrap(windows.first, "Chrome opened no window")
        let url = URL(string: "https://example.com/?thirdhand=\(UUID().uuidString)")!
        let opened = try await tabs.open(url, in: .chrome)
        XCTAssertEqual(opened.windowID, before.id)
        XCTAssertNotNil(opened.tab.id)
        XCTAssertNotEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, pid, "Chrome was not brought forward")

        let afterWindows = try await tabs.windows(.chrome)
        let after = try XCTUnwrap(afterWindows.first { $0.id == before.id })
        XCTAssertEqual(after.tabs.count, before.tabs.count + 1)
        XCTAssertEqual(after.activeTabIndex, before.activeTabIndex, "the window's current tab stayed in front")
        XCTAssertEqual(after.tabs.last?.url, url.absoluteString)
        XCTAssertEqual(after.tabs.last?.id, opened.tab.id)

        let entry = try XCTUnwrap(ledger.entries.first)
        XCTAssertEqual(entry.kind, .tabOpened)
        XCTAssertEqual(entry.undo, .closeTab(app: Browser.chrome.bundleID, identifier: opened.identifier))
        XCTAssertTrue(entry.cleanupByDefault)

        // The undo needs only the identifier: a BrowserTabs with no instance finds the same process from it.
        try await BrowserTabs().close(identifier: opened.identifier)
        let closedWindows = try await tabs.windows(.chrome)
        let closed = try XCTUnwrap(closedWindows.first { $0.id == before.id })
        XCTAssertEqual(closed.tabs.map(\.id), before.tabs.map(\.id))
        do {
            try await BrowserTabs().close(identifier: opened.identifier)
            XCTFail("expected not_found the second time")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .notFound)
        }
        Report.note("Chrome by pid: windows \(windows.count), tabs \(before.tabs.count) → \(after.tabs.count) → \(closed.tabs.count); active tab kept \(after.activeTabIndex.map(String.init) ?? "?"); opened in background; undo by identifier closed it; second undo not_found")
    }

    func quitChrome(_ pid: pid_t, _ profile: URL) async {
        await Live.quit(pid, runner: AppleEventRunner())
        try? FileManager.default.removeItem(at: profile)
    }
}
