import Foundation
import HostKit
import MacAX
import MacDisplay
import MacInput
import MacSystem

/// arc-cua's driver, ported onto the host's modules: observe one exact window, act on a snapshot of it in the
/// background, and refuse to act when the app changed under the snapshot.
///
/// * Before acting on a snapshot, structural changes since it (a sheet, window or menu that came or went) are looked
///   up; if the window now shows other elements, nothing is done and the result is `changed`, with a fresh snapshot.
/// * The target must still mean what it meant (its semantic guard); otherwise the result is `stale`, also fresh.
/// * A window that is gone fails with `target_unavailable`: find the app's window again.
/// * Input events go to a window on a display: a minimized window or a hidden app's is parked out of sight first,
///   and `release` puts it back.
///
/// MacAX reads and acts through accessibility; MacInput delivers events to the process; MacDisplay parks and
/// captures. The driver only sequences them, as arc-cua's `Driver` does.
public final class DesktopDriver: @unchecked Sendable {
    public struct Outcome: Sendable {
        /// done; changed (structure changed since the snapshot) or stale (target changed), when nothing was done.
        public var status: String
        /// A fresh snapshot when nothing was done, or when the action ran and settled.
        public var fresh: Snapshot?
        public var changes: [String] = []
        public var elapsedMs: Double
        public var settled: SettleReport?
        public var channel: ChannelUse?
        public var parked = false
    }

    public let snapshots = SnapshotStore()
    let apps: AXAppRegistry
    let parking: WindowParking

    public init(apps: AXAppRegistry = .shared, parking: WindowParking = .shared) {
        self.apps = apps
        self.parking = parking
    }

    func app(_ pid: Int32) throws -> AXApp { try apps.app(pid) }

    // MARK: Reading

    public func windows(pid: Int32) throws -> [WindowInfo] {
        parking.marked(try app(pid).windows())
    }

    public func observe(pid: Int32, windowID: UInt32?) throws -> Snapshot {
        try app(pid).observe(windowID: windowID)
    }

    /// The window after an action: the same one, else the app's current one when the action closed it; nil when the
    /// app is gone.
    func observeAfter(pid: Int32, windowID: UInt32?) -> Snapshot? {
        if let snapshot = try? observe(pid: pid, windowID: windowID) { return snapshot }
        return try? observe(pid: pid, windowID: nil)
    }

    public func settle(
        _ snapshot: Snapshot, reaction: Double, quiet: Double, timeout: Double, isCancelled: @escaping @Sendable () -> Bool
    ) throws -> (Snapshot?, SettleReport) {
        let app = try app(snapshot.pid)
        let report = app.settle(since: snapshot.context[AXApp.notificationsSeenKey]?.intValue, reaction: reaction, quiet: quiet,
                                timeout: timeout, watching: snapshot, isCancelled: isCancelled)
        if report.cancelled { throw HostError(.cancelled, "Cancelled; nothing more was done") }
        let fresh = observeAfter(pid: snapshot.pid, windowID: snapshot.windowID)
        return (fresh, Self.seen(report, before: snapshot, after: fresh))
    }

    public func wait(_ snapshot: Snapshot, timeout: Double, isCancelled: @escaping @Sendable () -> Bool) throws -> Snapshot {
        let app = try app(snapshot.pid)
        let marker = snapshot.context[AXApp.changesSeenKey]?.intValue ?? app.changeMarker
        _ = try app.waitForStructureChange(since: marker, timeout: timeout, isCancelled: isCancelled)
        return try observe(pid: snapshot.pid, windowID: snapshot.windowID)
    }

    public func commands(pid: Int32, query: String?) throws -> [MenuCommand] {
        try app(pid).commands(query: query)
    }

    public func isParked(_ pid: Int32) -> Bool { parking.isParked(pid: pid) }

    /// A reaction no notification announced (a web checkbox): the window shows something else.
    static func seen(_ report: SettleReport, before: Snapshot?, after: Snapshot?) -> SettleReport {
        guard !report.reacted, let before, let after, AXApp.showsChange(from: before, to: after) else { return report }
        var seen = report
        seen.reacted = true
        return seen
    }

    // MARK: Acting

    /// The element kinds that need a target, as arc-cua checks before acting.
    static let targeted: Set<ActionKind> = Set(ActionKind.allCases).subtracting([.pressKey, .hotkey, .scroll, .wait])

    /// arc-cua's `_action` checks: the element is in the snapshot, offers the action, and has a value to enter.
    static func validate(_ snapshot: Snapshot, _ kind: ActionKind, element: String?, value: JSONValue?) throws -> Element? {
        guard targeted.contains(kind) else { return nil }
        guard let element, !element.isEmpty else { throw HostError.invalidArguments("\(kind.rawValue) needs a target element id") }
        guard let found = snapshot.elements.first(where: { $0.id == element }) else {
            throw HostError(.elementNotFound, "No element '\(element)' in this snapshot")
        }
        if !found.actions.contains(kind), ![.dragTo, .dragBy].contains(kind) {
            throw HostError(.actionNotOffered, "\(kind.rawValue) is not offered for \(element) (\(found.role))")
        }
        if [.typeText, .setValue].contains(kind), value == nil || value == .null {
            throw HostError.invalidArguments("\(kind.rawValue) needs a value")
        }
        return found
    }

    /// A drag from an element: to another element of the snapshot (`to`), or by `dx`, `dy` points.
    public struct Drag: Sendable {
        public var to: String?
        public var dx: Double?
        public var dy: Double?
        public init(to: String? = nil, dx: Double? = nil, dy: Double? = nil) { self.to = to; self.dx = dx; self.dy = dy }
    }

    /// Perform one action on an element of `snapshot`, in its window, if the app has not changed under it.
    public func act(
        _ snapshot: Snapshot, _ kind: ActionKind, element: String?, value: JSONValue?, key: KeyChord?, direction: String?,
        modifiers: KeyModifiers, drag: Drag = Drag(), settle: Bool, input: InputDelivering,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> Outcome {
        let started = HostClock.nowMs()
        let target = try Self.validate(snapshot, kind, element: element, value: value)
        let app = try app(snapshot.pid)
        if let refused = try structural(app, snapshot, started: started) { return refused }
        let before = settle ? app.settleProbe() : nil
        if isCancelled() { throw HostError(.cancelled, "Cancelled; nothing was done") }

        let channel: ChannelUse
        do {
            if kind == .dragTo || kind == .dragBy {
                channel = try self.drag(from: target, in: snapshot, kind, drag, app: app, input: input)
            } else {
                channel = try app.perform(kind, element: target?.id, in: snapshot, value: value, key: key, direction: direction,
                                          modifiers: modifiers, input: input)
            }
        } catch let error as HostError where error.code == .staleState {
            return Outcome(status: "stale", fresh: try observe(pid: snapshot.pid, windowID: snapshot.windowID),
                           elapsedMs: HostClock.elapsedMs(since: started), parked: isParked(snapshot.pid))
        }
        return settled(app, snapshot.pid, snapshot.windowID, before: before, actedOn: snapshot, settle: settle, channel: channel,
                       started: started, isCancelled: isCancelled)
    }

    private func drag(
        from source: Element?, in snapshot: Snapshot, _ kind: ActionKind, _ drag: Drag, app: AXApp, input: InputDelivering
    ) throws -> ChannelUse {
        guard let source else { throw HostError.invalidArguments("\(kind.rawValue) needs a target element id") }
        if case .stale(let reason) = try app.freshness(of: snapshot, element: source.id) { throw HostError(.staleState, reason) }
        guard let from = source.bounds?.center else { throw HostError.unsupported("\(source.id) has no position to drag from") }
        let end: Point
        if kind == .dragTo {
            guard let to = drag.to else { throw HostError.invalidArguments("DRAG_TO needs to: the element to drop on") }
            guard let destination = snapshot.elements.first(where: { $0.id == to }) else {
                throw HostError(.elementNotFound, "No element '\(to)' in this snapshot")
            }
            guard let point = destination.bounds?.center else { throw HostError.unsupported("\(to) has no position to drop on") }
            end = point
        } else {
            guard let dx = drag.dx, let dy = drag.dy else { throw HostError.invalidArguments("DRAG_BY needs dx and dy") }
            end = Point(x: from.x + dx, y: from.y + dy)
        }
        let target = InputTarget(pid: snapshot.pid, windowID: snapshot.windowID, windowBounds: snapshot.windowBounds)
        return try input.drag(target, along: [from, end], modifiers: [])
    }

    /// A `changed` outcome when the app's structure changed under `snapshot`.
    private func structural(_ app: AXApp, _ snapshot: Snapshot, started: Double) throws -> Outcome? {
        guard case .changed(let changes, let fresh) = try app.freshness(of: snapshot) else { return nil }
        return Outcome(status: "changed", fresh: fresh, changes: changes, elapsedMs: HostClock.elapsedMs(since: started),
                       parked: isParked(snapshot.pid))
    }

    /// The outcome of an action that ran: at once, or once the app settled, with a fresh snapshot.
    private func settled(
        _ app: AXApp, _ pid: Int32, _ windowID: UInt32?, before: Int?, actedOn: Snapshot?, settle: Bool, channel: ChannelUse?,
        started: Double, isCancelled: @escaping @Sendable () -> Bool
    ) -> Outcome {
        guard settle else {
            return Outcome(status: "done", elapsedMs: HostClock.elapsedMs(since: started), channel: channel, parked: isParked(pid))
        }
        let report = app.settle(since: before, watching: actedOn, isCancelled: isCancelled)
        if report.cancelled {
            return Outcome(status: "done", elapsedMs: HostClock.elapsedMs(since: started), settled: report, channel: channel,
                           parked: isParked(pid))
        }
        let fresh = observeAfter(pid: pid, windowID: windowID)
        return Outcome(status: "done", fresh: fresh, elapsedMs: HostClock.elapsedMs(since: started),
                       settled: Self.seen(report, before: actedOn, after: fresh), channel: channel, parked: isParked(pid))
    }

    /// Run a menu command by path. The menu is read when the command runs, so nothing goes stale; it acts on the
    /// app's key window. With `settle`, the fresh snapshot is of the window an observation would read.
    /// Press a menu command. Commands act on the app's key window, and an app in the background may have none (a
    /// document opened behind the user's app reads Save as disabled), so with `input` the window (the given one,
    /// else the app's) holds key focus while the item is pressed, without being raised.
    public func runCommand(pid: Int32, path: [String], windowID: UInt32? = nil, input: InputDelivering? = nil, settle: Bool,
                           isCancelled: @escaping @Sendable () -> Bool) throws -> Outcome {
        let started = HostClock.nowMs()
        let app = try app(pid)
        let window = settle || input != nil ? try windowID ?? (try? app.resolveWindow()) : nil
        let before = settle ? app.settleProbe() : nil
        if isCancelled() { throw HostError(.cancelled, "Cancelled; nothing was done") }
        var channel: ChannelUse?
        if let input, let window {
            try input.withKeyFocus(InputTarget(pid: pid, windowID: window)) { channel = try app.runCommand(path: path) }
        } else {
            channel = try app.runCommand(path: path)
        }
        guard let channel else { throw HostError(.internalError, "The menu command did not run") }
        return settled(app, pid, window, before: before, actedOn: nil, settle: settle, channel: channel, started: started,
                       isCancelled: isCancelled)
    }

    // MARK: Raw input

    /// The window raw input goes to: the given one, else the snapshot's, else the app's (resolved once).
    public func inputWindow(pid: Int32, windowID: UInt32?, snapshot: Snapshot?) throws -> UInt32 {
        if let snapshot {
            guard snapshot.pid == pid, windowID == nil || windowID == snapshot.windowID, let window = snapshot.windowID else {
                throw HostError.invalidArguments("The snapshot is of window \(snapshot.windowID.map(String.init) ?? "?") of process \(snapshot.pid), not the target given")
            }
            return window
        }
        if let windowID { return windowID }
        return try app(pid).resolveWindow()
    }

    /// Send raw input to a point or the key focus of a window: refused as `changed` when the app changed under the
    /// snapshot, the window parked first when it is off every display.
    public func input(
        pid: Int32, windowID: UInt32?, snapshot: Snapshot?, settle: Bool, ledger: LedgerRecorder?,
        isCancelled: @escaping @Sendable () -> Bool, send: (InputTarget) throws -> ChannelUse
    ) throws -> Outcome {
        let started = HostClock.nowMs()
        let window = try inputWindow(pid: pid, windowID: windowID, snapshot: snapshot)
        let app = try app(pid)
        if let snapshot, let refused = try structural(app, snapshot, started: started) { return refused }
        let moved = try onDisplay(app, pid: pid, window: window, ledger: ledger)
        guard let bounds = WindowServer.window(window)?.bounds else { throw gone(pid, window) }
        // Out of sight the window read differently; compare a settle against it as it is now.
        let actedOn = settle && moved && snapshot != nil ? try? observe(pid: pid, windowID: window) : snapshot
        let before = settle ? app.settleProbe() : nil
        if isCancelled() { throw HostError(.cancelled, "Cancelled; nothing was done") }
        let channel = try send(InputTarget(pid: pid, windowID: window, windowBounds: bounds))
        return settled(app, pid, window, before: before, actedOn: actedOn, settle: settle, channel: channel, started: started,
                       isCancelled: isCancelled)
    }

    /// The window on a display: parked on the virtual display first when it is minimized or its app hidden. True when
    /// it moved; the notifications moving posts are let pass, so they are not taken for the app's reaction.
    private func onDisplay(_ app: AXApp, pid: Int32, window: UInt32, ledger: LedgerRecorder?) throws -> Bool {
        guard WindowServer.window(window) != nil else { throw gone(pid, window) }
        guard parking.needsParking(pid: pid, windowID: window) else { return false }
        let probe = app.settleProbe()
        _ = try parking.park(pid: pid, windowID: window, ledger: ledger)
        _ = app.settle(since: probe, reaction: SettleTiming.afterParking.reaction, quiet: SettleTiming.afterParking.quiet,
                       timeout: SettleTiming.afterParking.timeout)
        return true
    }

    private func gone(_ pid: Int32, _ window: UInt32) -> HostError {
        HostError(.targetUnavailable, "Window \(window) of process \(pid) is gone (closed, or replaced by a new one); find the app's window again.")
    }

    /// A PNG of the window with any sheet attached to it; `scale` is image pixels per window point.
    public func screenshot(pid: Int32, windowID: UInt32?, snapshot: Snapshot?, ledger: LedgerRecorder?) async throws -> MacDisplay.Screenshot {
        let window = try inputWindow(pid: pid, windowID: windowID, snapshot: snapshot)
        _ = try onDisplay(try app(pid), pid: pid, window: window, ledger: ledger)
        do {
            return try await WindowCapture.screenshot(windowID: window, pid: pid)
        } catch let error as HostError where error.code != .permissionDenied && !PermissionsReport.current().screenRecording {
            throw HostError(.permissionDenied, "Screen Recording is not granted to the host: \(error.message)")
        }
    }

    /// The text Vision reads in the window, with the window parked first when it is off every display.
    public func readText(pid: Int32, windowID: UInt32?, snapshot: Snapshot?, fast: Bool, ledger: LedgerRecorder?) async throws -> OCRResult {
        let window = try inputWindow(pid: pid, windowID: windowID, snapshot: snapshot)
        _ = try onDisplay(try app(pid), pid: pid, window: window, ledger: ledger)
        var options = OCROptions()
        if fast { options.level = .fast }
        return try await OCR.observe(windowID: window, options: options)
    }

    // MARK: Releasing

    /// Stop working with an app, or every app, and put back windows parked to work in them. Their snapshots expire.
    public func release(pid: Int32?) -> [Int32] {
        snapshots.forget(pid: pid)
        if let pid {
            let worked = apps.release(pid)
            let unparked = parking.release(pid: pid)
            return worked || unparked ? [pid] : []
        }
        return Array(Set(apps.releaseAll() + parking.releaseAll())).sorted()
    }
}

/// Run blocking accessibility and input work off Swift's cooperative threads.
enum Blocking {
    private static let queue = DispatchQueue(label: "com.hench.sdk.driver", qos: .userInitiated, attributes: .concurrent)

    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}

extension Rect {
    var center: Point { Point(x: x + width / 2, y: y + height / 2) }
}
