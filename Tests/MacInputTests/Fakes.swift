import CoreGraphics
import Foundation
import HostKit
@testable import MacInput

/// A window directory with fixed windows, for addressing tests.
struct FakeDirectory: WindowDirectory {
    var running: Set<pid_t> = [42]
    var windows: [WindowInfo] = []
    /// Windows that exist but are not on a display (minimized, hidden).
    var offDisplay: Set<UInt32> = []
    var sheets: [UInt32: [UInt32]] = [:]
    var focused: [pid_t: UInt32] = [:]

    func isRunning(_ pid: pid_t) -> Bool { running.contains(pid) }
    func name(of pid: pid_t) -> String { "Editor" }
    func onScreenWindows(of pid: pid_t) -> [WindowInfo] { windows.filter { $0.pid == pid } }
    func exists(_ window: UInt32) -> Bool { offDisplay.contains(window) || windows.contains { $0.windowID == window } }
    func attachedWindows(of window: UInt32, pid: pid_t) -> [UInt32] { sheets[window] ?? [] }
    func focusedWindow(of pid: pid_t) -> UInt32? { focused[pid] }
}

func window(_ id: UInt32, _ x: Double, _ y: Double, _ width: Double, _ height: Double, pid: pid_t = 42) -> WindowInfo {
    WindowInfo(windowID: id, pid: pid, title: "w\(id)", onScreen: true, bounds: Rect(x: x, y: y, width: width, height: height))
}

/// A settable clock, front app and restore log for the activation guard.
final class FakeDesktop: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Double = 1_000
    private var _front: pid_t? = 7
    private var _restores: [(pid_t, UInt32?)] = []
    var restoreSucceeds = true
    var keyWindows: [pid_t: UInt32] = [7: 70]

    var now: Double {
        get { lock.withLock { _now } }
        set { lock.withLock { _now = newValue } }
    }
    var front: pid_t? {
        get { lock.withLock { _front } }
        set { lock.withLock { _front = newValue } }
    }
    var restores: [(pid_t, UInt32?)] { lock.withLock { _restores } }

    var environment: ActivationGuard.Environment {
        ActivationGuard.Environment(
            now: { self.now },
            frontPID: { self.front },
            keyWindow: { self.keyWindows[$0] },
            restore: { pid, window in
                self.lock.withLock { self._restores.append((pid, window)) }
                if self.restoreSucceeds { self.front = pid }
                return self.restoreSucceeds
            }
        )
    }
}

final class RecordingLedger: LedgerRecorder, @unchecked Sendable {
    private let lock = NSLock()
    private var _entries: [LedgerEntry] = []
    var entries: [LedgerEntry] { lock.withLock { _entries } }
    func record(_ entry: LedgerEntry) { lock.withLock { _entries.append(entry) } }
}
