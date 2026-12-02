import AppKit
import Foundation
import HostKit

extension DataUndo {
    /// Quits an app the run launched, gracefully only: an app asking about unsaved changes is left open and
    /// reported, since forcing it would lose work. A pid now owned by another app is left alone.
    func quitApp(_ pid: Int32, bundleID: String?) async throws -> Outcome {
        guard ProcessExit.isRunning(pid), let app = NSRunningApplication(processIdentifier: pid) else {
            return Outcome(done: true, "pid \(pid) had already quit")
        }
        if let bundleID, app.bundleIdentifier != bundleID {
            return Outcome(done: true, "pid \(pid) now belongs to \(app.bundleIdentifier ?? "another process"); left alone")
        }
        let result = try await AppLifecycle().quit(pid: pid, force: false, timeout: .seconds(5))
        if result.terminated { return Outcome(done: true, "quit \(bundleID ?? "pid \(pid)")") }
        return Outcome(done: false, "\(bundleID ?? "pid \(pid)") stayed open (\(result.reason ?? "unknown"))")
    }

    func hideApp(_ pid: Int32) async throws -> Outcome {
        guard ProcessExit.isRunning(pid) else { return Outcome(done: true, "pid \(pid) is no longer running") }
        let changed = try await AppLifecycle().hide(pid: pid)
        return Outcome(done: true, changed ? "hid pid \(pid)" : "pid \(pid) was already hidden")
    }

    func unhideApp(_ pid: Int32) async throws -> Outcome {
        guard ProcessExit.isRunning(pid) else { return Outcome(done: true, "pid \(pid) is no longer running") }
        try await AppLifecycle().unhide(pid: pid, activate: false)
        return Outcome(done: true, "showed pid \(pid)")
    }
}
