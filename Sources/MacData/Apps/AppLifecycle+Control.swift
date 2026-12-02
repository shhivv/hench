import AppKit
import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// How a quit went.
public struct QuitResult: Codable, Hashable, Sendable {
    public var pid: Int32
    public var terminated: Bool
    /// The app was force-quit after it did not quit gracefully.
    public var forced: Bool
    /// The app stayed open after the graceful request.
    public var refused: Bool
    /// Why it stayed open, when known: unsaved_changes, dialog or unknown.
    public var reason: String?
    public var elapsedMs: Double

    enum CodingKeys: String, CodingKey {
        case pid, terminated, forced, refused, reason
        case elapsedMs = "elapsed_ms"
    }
}

extension AppLifecycle {
    /// Kind of the undo that shows an app the run hid.
    public static let unhideAppUndo = "unhide_app"

    /// Asks an app to quit; if it is still open after `timeout`, reports why (it is asking about unsaved changes,
    /// or another dialog is up) and force-quits only when `force` is set. A quit cannot be undone; it is
    /// recorded without one.
    public func quit(pid: Int32, force: Bool = false, timeout: Duration = .seconds(5), ledger: LedgerRecorder? = nil) async throws -> QuitResult {
        let app = try runningApp(pid, action: "quit")
        let started = HostClock.nowMs()
        _ = app.terminate()
        var terminated = await ProcessExit.wait(pid: pid, timeout: timeout)
        var reason: String?
        var forced = false
        if !terminated {
            reason = Self.blockingDialog(pid) ?? "unknown"
            if force {
                forced = true
                _ = app.forceTerminate()
                terminated = await ProcessExit.wait(pid: pid, timeout: .seconds(3))
            }
        }
        if terminated {
            ledger?.record(LedgerEntry(
                kind: .other, subject: ["action": "app_quit", "pid": .number(Double(pid)), "bundle_id": app.bundleIdentifier.map(JSONValue.string) ?? .null,
                                        "forced": .bool(forced)],
                undo: nil, cleanupByDefault: false
            ))
        }
        return QuitResult(pid: pid, terminated: terminated, forced: forced, refused: reason != nil, reason: reason,
                          elapsedMs: HostClock.elapsedMs(since: started))
    }

    /// Hides an app; true when it was showing. Recorded with an undo that shows it again.
    @discardableResult
    public func hide(pid: Int32, ledger: LedgerRecorder? = nil) async throws -> Bool {
        let app = try runningApp(pid, action: "hide")
        guard !app.isHidden else { return false }
        // hide() and unhide() report failure even when they work, so the outcome is read back instead.
        _ = app.hide()
        guard await Self.settle(within: .seconds(2), { NSRunningApplication(processIdentifier: pid)?.isHidden == true }) else {
            throw HostError(.commandFailed, "\(app.localizedName ?? "The app") did not hide")
        }
        ledger?.record(LedgerEntry(
            kind: .other, subject: ["action": "app_hidden", "pid": .number(Double(pid)), "bundle_id": app.bundleIdentifier.map(JSONValue.string) ?? .null],
            undo: .custom(kind: Self.unhideAppUndo, arguments: ["pid": .number(Double(pid))]), cleanupByDefault: true
        ))
        return true
    }

    /// Shows a hidden app without bringing it forward, unless `activate` is set. Showing is recorded with a
    /// `.hideApp` undo; activating with a `.restoreFocus` undo naming the app that was in front. macOS may
    /// refuse to let a background process activate another app; that is `command_failed`.
    public func unhide(pid: Int32, activate: Bool = false, ledger: LedgerRecorder? = nil) async throws {
        let app = try runningApp(pid, action: "show")
        if app.isHidden {
            _ = app.unhide()
            guard await Self.settle(within: .seconds(2), { NSRunningApplication(processIdentifier: pid)?.isHidden == false }) else {
                throw HostError(.commandFailed, "\(app.localizedName ?? "The app") did not show")
            }
            ledger?.record(LedgerEntry(kind: .appUnhidden, subject: ["pid": .number(Double(pid))], undo: .hideApp(pid: pid), cleanupByDefault: true))
        }
        guard activate else { return }
        let front = WindowServer.frontWindow()
        _ = app.activate()
        guard await Self.settle(within: .seconds(2), { NSRunningApplication(processIdentifier: pid)?.isActive == true }) else {
            throw HostError(.commandFailed, "macOS did not let \(app.localizedName ?? "the app") come forward")
        }
        if let front, front.pid != pid {
            ledger?.record(LedgerEntry(
                kind: .appActivated, subject: ["pid": .number(Double(pid)), "previous_pid": .number(Double(front.pid))],
                undo: .restoreFocus(pid: front.pid, windowID: front.windowID), cleanupByDefault: true
            ))
        }
    }

    /// Waits for app state to change. NSRunningApplication only learns of hiding and activation asynchronously
    /// (a fresh instance per check sees it soonest), with no event this process can wait on without a main
    /// run loop, so this checks every 20 ms up to the limit.
    static func settle(within limit: Duration, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    func runningApp(_ pid: Int32, action: String) throws -> NSRunningApplication {
        try ProtectedApps.check(bundleID: nil, pid: pid, action: action)
        guard let app = NSRunningApplication(processIdentifier: pid), ProcessExit.isRunning(pid) else {
            throw HostError(.appNotRunning, "No app is running with pid \(pid)", details: ["pid": .number(Double(pid))])
        }
        try ProtectedApps.check(bundleID: app.bundleIdentifier, pid: pid, action: action)
        return app
    }

    /// Why an app that was asked to quit is still open, read through accessibility when the host has it: a
    /// sheet or dialog offering to save means unsaved changes. Nil when nothing can be seen.
    static func blockingDialog(_ pid: Int32) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXElement.application(pid)
        app.setMessagingTimeout(0.5)
        for window in app.elements(kAXWindowsAttribute) {
            let dialogs = ([window] + window.children).filter {
                $0.role == kAXSheetRole || $0.subrole == kAXDialogSubrole || $0.subrole == kAXSystemDialogSubrole
            }
            for dialog in dialogs {
                let titles = buttonTitles(in: dialog, depth: 3).map { $0.lowercased() }
                return titles.contains { $0.contains("save") || $0.contains("revert") } ? "unsaved_changes" : "dialog"
            }
        }
        return nil
    }

    private static func buttonTitles(in element: AXElement, depth: Int) -> [String] {
        guard depth > 0 else { return [] }
        return element.children.flatMap { child -> [String] in
            (child.role == kAXButtonRole ? [child.title ?? ""] : []) + buttonTitles(in: child, depth: depth - 1)
        }
    }
}
