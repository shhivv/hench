import Foundation
import HostKit

/// Gives background control a window when the app has none on a display. A minimized window, or a hidden app's
/// windows, move onto the virtual display and are unminimized or unhidden there without activating the app, so
/// they render, expose accessibility and take input while the user sees nothing. `release` puts everything back:
/// minimized or hidden again, then moved to where they were. Windows only move while out of sight.
/// A port of arc-cua's `WindowParking`, which parked 5/5 minimized and hidden windows.
public final class WindowParking: @unchecked Sendable {
    /// The parking every part of the host shares.
    public static let shared = WindowParking()

    /// What one park did.
    public struct ParkResult: Sendable {
        public let pid: Int32
        /// Windows now on the virtual display.
        public let windowIDs: [UInt32]
        public let displayBounds: Rect
        public let unhid: Bool
        /// The minimized window brought back, if one was.
        public let unminimized: UInt32?
        /// The app was already parked with the wanted window; nothing moved.
        public let alreadyParked: Bool
        /// What was reported to the ledger (one `.windowParked` per window).
        public let entries: [LedgerEntry]
        public let elapsedMs: Double
    }

    struct ParkedWindow: Hashable {
        let windowID: UInt32
        let title: String
        let originalFrame: Rect
        let parkedAt: Point
    }

    struct Session {
        let pid: Int32
        let windows: [ParkedWindow]
        let displayBounds: Rect
        let unhid: Bool
        let unminimized: UInt32?
    }

    private let backend: ParkingBackend
    private let display: ParkingDisplay
    /// Parks and releases one at a time: they move windows and hold the display.
    private let operations = NSLock()
    /// Guards `sessions`, so queries never wait behind a park.
    private let state = NSLock()
    private var sessions: [Int32: Session] = [:]

    public init(backend: ParkingBackend = AXParkingBackend(), display: ParkingDisplay = VirtualDisplay.shared) {
        self.backend = backend
        self.display = display
    }

    // MARK: Queries

    /// Whether the app has windows on the virtual display, to be put back by `release`.
    public func isParked(pid: Int32) -> Bool {
        state.withLock { sessions[pid] != nil }
    }

    /// The app's windows on the virtual display.
    public func parkedWindowIDs(pid: Int32) -> [UInt32] {
        state.withLock { sessions[pid]?.windows.map(\.windowID) ?? [] }
    }

    /// Every parked window.
    public var parkedWindowIDs: Set<UInt32> {
        state.withLock { Set(sessions.values.flatMap { $0.windows.map(\.windowID) }) }
    }

    /// Apps with parked windows.
    public var parkedPIDs: [Int32] {
        state.withLock { Array(sessions.keys).sorted() }
    }

    /// The windows with `parked` set for those on the virtual display.
    public func marked(_ windows: [WindowInfo]) -> [WindowInfo] {
        let (ids, displays) = state.withLock { (Set(sessions.values.flatMap { $0.windows.map(\.windowID) }), sessions.values.map(\.displayBounds)) }
        return windows.map { window in
            var window = window
            window.parked = ids.contains(window.windowID) || window.bounds.map { bounds in displays.contains { $0.contains(bounds.origin) } } ?? false
            return window
        }
    }

    /// Whether input or capture would need the app parked first: `windowID` (or, without one, every window of
    /// the app) is not on a display because it is minimized or the app is hidden.
    public func needsParking(pid: Int32, windowID: UInt32? = nil) -> Bool {
        if let windowID { return backend.onScreenFrame(windowID: windowID) == nil }
        // Hidden first: the window server lists a hiding app's windows for a moment after it reports hidden.
        if backend.isHidden(pid: pid) { return true }
        guard AppWindows.onScreen(pid: pid).isEmpty else { return false }
        return ((try? backend.windows(pid: pid)) ?? []).contains(where: \.minimized)
    }

    // MARK: Parking

    /// Parks the app's windows; `windowID` names the minimized window to bring when there are several.
    /// Each parked window is reported to `ledger` as `.windowParked` with an `.unpark` undo.
    public func park(pid: Int32, windowID: UInt32? = nil, ledger: LedgerRecorder? = nil) throws -> ParkResult {
        operations.lock()
        defer { operations.unlock() }
        let started = HostClock.nowMs()
        pruneEnded()
        if let session = state.withLock({ sessions[pid] }) {
            let wanted = session.windows.filter { windowID == nil || $0.windowID == windowID }
            // Still there unless the app was hidden or the window minimized or moved off since.
            if wanted.contains(where: { Self.onDisplay(backend.onScreenFrame(windowID: $0.windowID), session.displayBounds) }) {
                return result(session, alreadyParked: true, entries: [], started: started)
            }
            restore(pid)  // Bring the window again, or another window instead.
        }
        let hidden = backend.isHidden(pid: pid)
        let plan = ParkingPlan.choose(windows: try backend.windows(pid: pid), hidden: hidden, wanted: windowID)
        guard !plan.moving.isEmpty else {
            throw HostError(.targetUnavailable, "The app (process ID \(pid)) has no window the host can reach. Its windows may be closed or on another desktop.",
                            details: ["pid": .number(Double(pid))])
        }
        let bounds = try display.acquireBounds()
        let slot = state.withLock { sessions.values.reduce(0) { $0 + $1.windows.count } }
        var parked: [ParkedWindow] = []
        for window in plan.moving {
            guard let frame = window.frame else { continue }
            // Cascade, so windows of several apps sharing the display do not sit exactly on one another.
            let step = Double((slot + parked.count) % 12) * 30
            let target = Point(x: bounds.x + 40 + step, y: bounds.y + 40 + step)
            backend.move(pid: pid, windowID: window.windowID, to: target)
            parked.append(ParkedWindow(windowID: window.windowID, title: window.title, originalFrame: frame, parkedAt: target))
        }
        guard !parked.isEmpty else {
            display.release()
            throw HostError(.targetUnavailable, "The app's window could not be moved for background control", details: ["pid": .number(Double(pid))])
        }
        let session = Session(pid: pid, windows: parked, displayBounds: bounds, unhid: hidden, unminimized: plan.unminimize?.windowID)
        state.withLock { sessions[pid] = session }
        do {
            if hidden { try backend.setHidden(pid: pid, false) }
        } catch {
            restore(pid)
            throw error
        }
        if let window = plan.unminimize { backend.setMinimized(pid: pid, windowID: window.windowID, false) }
        // Unhiding can put windows back near the user's screen; move them again until all are out of sight.
        let landed = Poll.until(timeout: 3) {
            let pending = parked.filter { !Self.onDisplay(backend.onScreenFrame(windowID: $0.windowID), bounds) }
            for window in pending { backend.move(pid: pid, windowID: window.windowID, to: window.parkedAt) }
            return pending.isEmpty
        }
        guard landed else {
            restore(pid)
            throw HostError(.targetUnavailable, "The app's window did not open for background control", details: ["pid": .number(Double(pid))])
        }
        let entries = parked.map { window in
            LedgerEntry(
                kind: .windowParked,
                subject: ["pid": .number(Double(pid)), "window_id": .number(Double(window.windowID)), "title": .string(window.title),
                          "hidden": .bool(hidden), "minimized": .bool(window.windowID == plan.unminimize?.windowID),
                          "frame": (try? JSONValue.encode(window.originalFrame)) ?? .null],
                undo: .unpark(pid: pid, windowID: window.windowID), cleanupByDefault: true
            )
        }
        entries.forEach { ledger?.record($0) }
        log.info("Parked pid \(pid) windows \(parked.count) hidden \(hidden) in \(HostClock.elapsedMs(since: started)) ms")
        return result(session, alreadyParked: false, entries: entries, started: started)
    }

    /// Puts the app's parked windows back: minimized or hidden again, then moved (and sized) as they were.
    /// False when the app had nothing parked.
    @discardableResult
    public func release(pid: Int32) -> Bool {
        operations.lock()
        defer { operations.unlock() }
        return restore(pid)
    }

    /// Releases every app; returns their pids.
    @discardableResult
    public func releaseAll() -> [Int32] {
        operations.lock()
        defer { operations.unlock() }
        return state.withLock { Array(sessions.keys) }.sorted().filter { restore($0) }
    }

    /// Runs an `.unpark` undo; false for any other undo.
    public func undo(_ undo: LedgerEntry.Undo) -> Bool {
        guard case .unpark(let pid, _) = undo else { return false }
        release(pid: pid)
        return true
    }

    // MARK: Internals

    @discardableResult
    private func restore(_ pid: Int32) -> Bool {
        guard let session = state.withLock({ sessions.removeValue(forKey: pid) }) else { return false }
        defer { display.release() }
        guard backend.isRunning(pid: pid) else { return true }
        let started = HostClock.nowMs()
        if let id = session.unminimized {
            backend.setMinimized(pid: pid, windowID: id, true)
            Poll.until(timeout: 2) { backend.isMinimized(pid: pid, windowID: id) }
        }
        if session.unhid {
            do { try backend.setHidden(pid: pid, true) } catch { log.error("Could not hide pid \(pid) again: \(String(describing: error))") }
            Poll.until(timeout: 2) { backend.isHidden(pid: pid) }
        }
        // An app reports hidden before its windows finish fading out; moving one back sooner would flash it on
        // the user's screen.
        Poll.until(timeout: 2) { session.windows.allSatisfy { backend.onScreenFrame(windowID: $0.windowID) == nil } }
        for window in session.windows {
            backend.move(pid: pid, windowID: window.windowID, to: window.originalFrame.origin)
            let now = (try? backend.windows(pid: pid))?.first { $0.windowID == window.windowID }?.frame
            if let now, abs(now.width - window.originalFrame.width) > 1 || abs(now.height - window.originalFrame.height) > 1 {
                backend.resize(pid: pid, windowID: window.windowID, width: window.originalFrame.width, height: window.originalFrame.height)
            }
        }
        log.info("Released pid \(pid) windows \(session.windows.count) in \(HostClock.elapsedMs(since: started)) ms")
        return true
    }

    /// Forgets apps that quit, giving back their hold on the display.
    private func pruneEnded() {
        let ended = state.withLock { sessions.keys.filter { !backend.isRunning(pid: $0) } }
        for pid in ended {
            state.withLock { _ = sessions.removeValue(forKey: pid) }
            display.release()
        }
    }

    private func result(_ session: Session, alreadyParked: Bool, entries: [LedgerEntry], started: Double) -> ParkResult {
        ParkResult(pid: session.pid, windowIDs: session.windows.map(\.windowID), displayBounds: session.displayBounds, unhid: session.unhid,
                   unminimized: session.unminimized, alreadyParked: alreadyParked, entries: entries, elapsedMs: HostClock.elapsedMs(since: started))
    }

    /// The window's top-left corner is on the display, so it does not reach onto the user's screens.
    static func onDisplay(_ frame: Rect?, _ display: Rect) -> Bool {
        guard let frame else { return false }
        return frame.x >= display.x && frame.x < display.maxX && frame.y >= display.y && frame.y < display.maxY
    }
}
