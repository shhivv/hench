import AppKit
import Foundation
import HostKit
import MacSystem
import XCTest
@testable import MacScripting

/// Live tests: only with THIRDHAND_LIVE=1, only with Automation consent already granted (checked silently),
/// against app instances the test starts itself and quits afterwards.
enum Live {
    static var enabled: Bool { ProcessInfo.processInfo.environment["THIRDHAND_LIVE"] == "1" }

    static func requireEnabled() throws {
        try XCTSkipUnless(enabled, "Live tests run only with THIRDHAND_LIVE=1")
    }

    /// Skips unless the host may already send events to `pid`; never prompts.
    static func requireConsent(_ pid: pid_t, _ name: String) throws {
        let status = AutomationConsent.status(for: .pid(pid))
        Report.note("\(name) automation consent: \(status.rawValue)")
        try XCTSkipUnless(status == .granted, "Automation consent for \(name) is \(status.rawValue); not prompting")
    }

    /// Starts a fresh instance of the app in the background, without restoring windows, and returns its pid.
    static func launchOwnInstance(_ appName: String, bundleID: String, arguments: [String] = []) throws -> pid_t {
        let before = Set(RunningApps.running(bundleID: bundleID).map(\.processIdentifier))
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", "-g", "-F", "-a", appName, "--args", "-ApplePersistenceIgnoreState", "YES"] + arguments
        try open.run()
        open.waitUntilExit()
        // `open` returns before the app registers; poll for the new process (at most 15 s).
        for _ in 0..<150 {
            if let app = RunningApps.running(bundleID: bundleID).first(where: { !before.contains($0.processIdentifier) }), app.isFinishedLaunching {
                return app.processIdentifier
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw XCTSkip("\(appName) did not start")
    }

    /// Quits our instance without saving, then forcefully if it lingers.
    static func quit(_ pid: pid_t, runner: AppleEventRunner) async {
        let quit = AppleEventRequest(eventClass: "aevt", eventID: "quit", parameters: [AEField("savo", .enumerated("no  "))], name: "quit")
        _ = try? await runner.send(quit, to: .pid(pid), timeout: 5)
        for _ in 0..<50 where ScriptSession.isAlive(pid) { try? await Task.sleep(nanoseconds: 100_000_000) }
        if ScriptSession.isAlive(pid) { RunningApps.app(pid)?.forceTerminate() }
    }
}

/// Collects what live tests saw, printed at the end of each test for the run's report.
enum Report {
    static func note(_ line: String) { print("[live] \(line)") }
}
