import CoreGraphics
import Foundation
import HostKit
import MacSystem

/// Input posted to one process and window in the background (tier 3): the user's pointer, front app and key
/// window are left alone. Key focus is lent to the target window only for the milliseconds a batch takes.
/// This is arc-cua's `macos_background` with the input parts of its `MacOSApp`.
public final class BackgroundInput: InputDelivering, @unchecked Sendable {
    public struct Options: Sendable {
        /// When SkyLight is unavailable, post with the public `CGEvent.postToPid` instead of failing. It cannot
        /// address a window or lend focus, and is reported as "cgevent.*". Off by default.
        public var allowPublicPostToPid: Bool
        /// Command chords: select all, then the menu item with that shortcut, through accessibility (arc-cua).
        public var chordsThroughAccessibility: Bool
        /// Scroll by moving the scroll bars of the scroll area under the point first (arc-cua's `scroll_at`).
        public var scrollBarsFirst: Bool

        public init(allowPublicPostToPid: Bool = false, chordsThroughAccessibility: Bool = true, scrollBarsFirst: Bool = true) {
            self.allowPublicPostToPid = allowPublicPostToPid
            self.chordsThroughAccessibility = chordsThroughAccessibility
            self.scrollBarsFirst = scrollBarsFirst
        }
    }

    public let options: Options
    /// Hands the front back when a target activates itself after input; drain its reports after each action.
    public let activation: ActivationGuard
    let directory: WindowDirectory
    let makePoster: (Options) throws -> EventPoster
    let pause: (Double) -> Void
    let shortcuts: ShortcutRunner

    /// Background input. `ledger` receives a focus entry when the guard cannot give the front back.
    public convenience init(options: Options = Options(), ledger: LedgerRecorder? = nil) {
        self.init(options: options, activation: ActivationGuard(ledger: ledger))
    }

    init(options: Options, activation: ActivationGuard, directory: WindowDirectory = LiveWindowDirectory(),
         makePoster: @escaping (Options) throws -> EventPoster = BackgroundInput.livePoster,
         pause: @escaping (Double) -> Void = BackgroundInput.sleep, shortcuts: ShortcutRunner = .live) {
        self.options = options
        self.activation = activation
        self.directory = directory
        self.makePoster = makePoster
        self.pause = pause
        self.shortcuts = shortcuts
    }

    static func livePoster(_ options: Options) throws -> EventPoster {
        do {
            return try SkyLightPoster(userKeyWindow: { LiveWindowDirectory().userKeyWindow(of: $0) })
        } catch let error as HostError where error.code == .privateAPIUnavailable && options.allowPublicPostToPid {
            HostLog.logger("input").info("SkyLight is unavailable; posting with CGEvent.postToPid as allowed")
            return PublicPoster()
        }
    }

    static func sleep(_ ms: Double) { if ms > 0 { usleep(useconds_t(ms * 1000)) } }

    // MARK: InputDelivering

    /// Clicks at a global point in the target window: arc-cua's move, primer click and clicks (count 1–3).
    public func click(_ target: InputTarget, at point: Point, button: MouseButton, count: Int, modifiers: KeyModifiers) throws -> ChannelUse {
        try scoped(target.pid) {
            let window = try InputAddressing.window(for: target, at: point, in: directory)
            return try clickWindow(target.pid, window, at: point, button: button, count: count, flags: modifiers.eventFlags)
        }
    }

    /// Presses at the first point, drags through the others and releases at the last, in the window under the first.
    public func drag(_ target: InputTarget, along path: [Point], modifiers: KeyModifiers) throws -> ChannelUse {
        guard let start = path.first, path.count >= 2 else { throw HostError.invalidArguments("A drag needs at least two points") }
        return try scoped(target.pid) {
            let window = try InputAddressing.window(for: target, at: start, in: directory)
            let poster = try makePoster(options)
            let steps = MousePlan.drag(path.map(\.cg), flags: modifiers.eventFlags)
            try lendingFocus(poster, target.pid, window.windowID) {
                try postMouse(steps, button: .left, poster: poster, pid: target.pid, window: window)
            }
            return ChannelUse(.processInput, "\(poster.mechanism).drag")
        }
    }

    /// Scrolls the content under a global point by `dx`, `dy` points; positive `dy` shows what is above.
    public func scroll(_ target: InputTarget, at point: Point, dx: Double, dy: Double) throws -> ChannelUse {
        try scoped(target.pid) {
            let window = try InputAddressing.window(for: target, at: point, in: directory)
            if options.scrollBarsFirst, shortcuts.scrollByBars(target.pid, point, dx, dy) {
                return ChannelUse(.accessibility, "ax.scroll_bars")
            }
            let poster = try makePoster(options)
            let event = try InputEvents.scroll(dx: dx, dy: dy, at: point.cg)
            try poster.post(event, to: target.pid, window: window.windowID, at: window.local(point.cg), authenticate: false)
            return ChannelUse(.processInput, "\(poster.mechanism).scroll")
        }
    }

    /// Presses a key or chord in the window that has key focus. Command chords go through accessibility first.
    public func press(_ target: InputTarget, chord: KeyChord) throws -> ChannelUse {
        try scoped(target.pid) {
            if options.chordsThroughAccessibility, chord.modifiers.contains(.command) {
                if chord.modifiers == [.command], chord.key == "A", shortcuts.selectAll(target.pid) {
                    return ChannelUse(.accessibility, "ax.select_all")
                }
                if shortcuts.menuShortcut(target.pid, chord) { return ChannelUse(.accessibility, "ax.menu_shortcut") }
            }
            let window = try InputAddressing.window(for: target, at: nil, in: directory)
            let poster = try makePoster(options)
            try lendingFocus(poster, target.pid, window.windowID) {
                try postKey(KeyStroke(code: chord.cgKeyCode, flags: chord.eventFlags), poster: poster, pid: target.pid)
                pause(30)
            }
            return ChannelUse(.processInput, "\(poster.mechanism).key")
        }
    }

    /// Types text as Unicode key events in bursts of 16 characters, handing key focus back between bursts.
    public func type(_ target: InputTarget, text: String) throws -> ChannelUse {
        try scoped(target.pid) {
            let window = try InputAddressing.window(for: target, at: nil, in: directory)
            let poster = try makePoster(options)
            for burst in KeyPlan.bursts(for: text) {
                guard !Task.isCancelled else { throw HostError(.cancelled, "Cancelled while typing") }
                guard directory.isRunning(target.pid) else {
                    throw HostError(.targetUnavailable, "\(directory.name(of: target.pid)) (process ID \(target.pid)) quit.")
                }
                try lendingFocus(poster, target.pid, window.windowID) {
                    for stroke in burst { try postKey(stroke, poster: poster, pid: target.pid) }
                    pause(20)
                }
            }
            return ChannelUse(.processInput, "\(poster.mechanism).type")
        }
    }

    /// Lets a window that was brought back from the Dock take key events. Deminiaturized while its app is in
    /// the background, a window is neither main nor key, and the app sends keys nowhere; a background click on
    /// an inert spot at its top makes it key, as a user's click would. Nil when there is no inert spot.
    public func makeKey(_ target: InputTarget) throws -> ChannelUse? {
        guard target.windowID != nil else { throw HostError.invalidArguments("Making a window key needs its window id") }
        return try scoped(target.pid) {
            let window = try InputAddressing.window(for: target, at: nil, in: directory)
            guard let bounds = window.bounds, let point = shortcuts.inertPoint(target.pid, bounds) else { return nil }
            return try clickWindow(target.pid, window, at: point, button: .left, count: 1, flags: [])
        }
    }

    /// Lends the window its app's key focus (as for key input; nothing is raised or activated) while `body` runs.
    public func withKeyFocus(_ target: InputTarget, _ body: () throws -> Void) throws {
        guard let windowID = target.windowID else { return try body() }
        try scoped(target.pid) {
            let poster = try makePoster(options)
            try lendingFocus(poster, target.pid, windowID, body)
        }
    }

    // MARK: Posting

    /// One input at a time, inside the activation guard's scope.
    func scoped<T>(_ pid: pid_t, _ body: () throws -> T) throws -> T {
        try ProtectedProcesses.refuse(pid)
        return try InputLock.shared.withLock {
            activation.begin(pid)
            defer { activation.end(pid) }
            return try body()
        }
    }

    func clickWindow(_ pid: pid_t, _ window: WindowInfo, at point: Point, button: MouseButton, count: Int, flags: CGEventFlags) throws -> ChannelUse {
        let poster = try makePoster(options)
        let steps = MousePlan.click(at: point.cg, button: button, count: count, flags: flags)
        try lendingFocus(poster, pid, window.windowID) {
            try postMouse(steps, button: button, poster: poster, pid: pid, window: window)
        }
        return ChannelUse(.processInput, "\(poster.mechanism).click")
    }

    func lendingFocus(_ poster: EventPoster, _ pid: pid_t, _ window: UInt32, _ body: () throws -> Void) throws {
        let loan = try poster.borrowFocus(pid: pid, window: window)
        defer { poster.restore(loan) }
        // The window server applies the focus change asynchronously; events sent at once can beat it.
        if loan != nil { pause(40) }
        try body()
    }

    func postMouse(_ steps: [MouseStep], button: MouseButton, poster: EventPoster, pid: pid_t, window: WindowInfo) throws {
        let source = InputEvents.source()
        let group = Int64(DispatchTime.now().uptimeNanoseconds & 0x7FFF_FFFF)
        for step in steps {
            let event = try InputEvents.mouse(step, button: button, source: source)
            try poster.setField(event, EventField.phase, step.phase)
            try poster.setField(event, EventField.clickState, step.clicks)
            try poster.setField(event, EventField.button, MousePlan.number(button))
            try poster.setField(event, EventField.subtype, 3)
            try poster.setField(event, EventField.targetPID, Int64(pid))
            try poster.setField(event, EventField.group, group)
            try poster.post(event, to: pid, window: window.windowID, at: window.local(step.point), authenticate: false)
            pause(step.delayMs)
        }
    }

    func postKey(_ stroke: KeyStroke, poster: EventPoster, pid: pid_t) throws {
        let source = InputEvents.source()
        for down in [true, false] {
            let event = try InputEvents.key(stroke, down: down, source: source)
            try poster.post(event, to: pid, window: nil, at: nil, authenticate: true)
            pause(8)
        }
    }
}

/// The accessibility steps background input takes first, injectable for tests.
struct ShortcutRunner {
    var selectAll: (pid_t) -> Bool
    var menuShortcut: (pid_t, KeyChord) -> Bool
    var scrollByBars: (pid_t, Point, Double, Double) -> Bool
    var inertPoint: (pid_t, Rect) -> Point?

    static let live = ShortcutRunner(
        selectAll: AccessibilityShortcuts.selectAll(pid:),
        menuShortcut: AccessibilityShortcuts.menuShortcut(pid:chord:),
        scrollByBars: AccessibilityShortcuts.scrollByBars(pid:at:dx:dy:),
        inertPoint: AccessibilityShortcuts.inertPoint(pid:bounds:)
    )
}

/// Serializes the host's input: lending key focus and taking the foreground touch state every app shares.
enum InputLock {
    static let shared = NSRecursiveLock()
}

extension Point {
    var cg: CGPoint { CGPoint(x: x, y: y) }
}

extension WindowInfo {
    /// A global point in the window's own coordinates, as the window server's window location field takes it.
    /// arc-cua passes the global point; on macOS 27 an app then places the click elsewhere in its window.
    func local(_ point: CGPoint) -> CGPoint {
        guard let bounds else { return point }
        return CGPoint(x: point.x - bounds.x, y: point.y - bounds.y)
    }
}
