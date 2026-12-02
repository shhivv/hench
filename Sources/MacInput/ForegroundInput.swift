import AppKit
import CoreGraphics
import Foundation
import HostKit
import MacSystem

/// Hardware-level input with the target briefly in front (tier 4), for what background input cannot reach:
/// drags, canvas apps, pop-ups and input methods. The user's front app, key window and pointer are put back
/// afterwards, and it refuses to start while the user is typing or holding a key or button.
public final class ForegroundInput: InputDelivering, @unchecked Sendable {
    public struct Options: Sendable {
        /// How long the target may take to come to the front.
        public var activationTimeoutMs: Double
        /// Pause after activation, for the window server to route input to the new front app.
        public var settleMs: Double

        public init(activationTimeoutMs: Double = 500, settleMs: Double = 50) {
            self.activationTimeoutMs = activationTimeoutMs
            self.settleMs = settleMs
        }
    }

    public let options: Options
    let userActivity: UserActivityProbe
    let ledger: LedgerRecorder?
    let desktop: ForegroundDesktop
    let directory: WindowDirectory
    let pause: (Double) -> Void
    private let logger = HostLog.logger("input")

    /// Foreground input that asks `userActivity` before acting; `ledger` gets a focus entry if restoring fails.
    public convenience init(userActivity: UserActivityProbe = HIDUserActivity(), options: Options = Options(), ledger: LedgerRecorder? = nil) {
        self.init(userActivity: userActivity, options: options, ledger: ledger, desktop: LiveForegroundDesktop(),
                  directory: LiveWindowDirectory(), pause: BackgroundInput.sleep)
    }

    init(userActivity: UserActivityProbe, options: Options, ledger: LedgerRecorder?, desktop: ForegroundDesktop,
         directory: WindowDirectory, pause: @escaping (Double) -> Void) {
        self.userActivity = userActivity
        self.options = options
        self.ledger = ledger
        self.desktop = desktop
        self.directory = directory
        self.pause = pause
    }

    /// Clicks at a global point with the real pointer, then puts the pointer back.
    public func click(_ target: InputTarget, at point: Point, button: MouseButton, count: Int, modifiers: KeyModifiers) throws -> ChannelUse {
        try inFront(target, at: point, "click") { source in
            let steps = MousePlan.click(at: point.cg, button: button, count: count, flags: modifiers.eventFlags, primer: false)
            try postMouse(steps, button: button, source: source)
        }
    }

    /// Drags the real pointer through global points, pressing at the first and releasing at the last.
    public func drag(_ target: InputTarget, along path: [Point], modifiers: KeyModifiers) throws -> ChannelUse {
        guard let start = path.first, path.count >= 2 else { throw HostError.invalidArguments("A drag needs at least two points") }
        return try inFront(target, at: start, "drag") { source in
            try postMouse(MousePlan.drag(path.map(\.cg), flags: modifiers.eventFlags), button: .left, source: source)
        }
    }

    /// Scrolls under a global point, moving the real pointer there first.
    public func scroll(_ target: InputTarget, at point: Point, dx: Double, dy: Double) throws -> ChannelUse {
        try inFront(target, at: point, "scroll") { source in
            try postMouse([MouseStep(type: .mouseMoved, point: point.cg, phase: 0, clicks: 0, delayMs: 15)], button: .left, source: source)
            desktop.post(try InputEvents.scroll(dx: dx, dy: dy, at: point.cg))
        }
    }

    /// Presses a chord as a person does: modifiers down, the key, modifiers up.
    public func press(_ target: InputTarget, chord: KeyChord) throws -> ChannelUse {
        try inFront(target, at: nil, "key") { source in
            try postChord(chord, source: source)
        }
    }

    /// Types text as Unicode key events to the front app's key window.
    public func type(_ target: InputTarget, text: String) throws -> ChannelUse {
        try inFront(target, at: nil, "type") { source in
            for burst in KeyPlan.bursts(for: text) {
                guard !Task.isCancelled else { throw HostError(.cancelled, "Cancelled while typing") }
                for stroke in burst {
                    for down in [true, false] {
                        desktop.post(try InputEvents.key(stroke, down: down, source: source))
                        pause(8)
                    }
                }
            }
        }
    }

    // MARK: Taking the front and giving it back

    func inFront(_ target: InputTarget, at point: Point?, _ name: String, _ body: (CGEventSource?) throws -> Void) throws -> ChannelUse {
        try ProtectedProcesses.refuse(target.pid)
        return try InputLock.shared.withLock {
            if let reason = userActivity.busyReason() {
                throw HostError(.userBusy, "Foreground input waits while the user is busy: \(reason)", details: ["reason": .string(reason)])
            }
            let userPID = desktop.frontPID()
            if desktop.screenLocked || userPID.map(desktop.isProtected) == true {
                throw HostError(.protectedTarget, "The screen is locked or a security prompt is in front; foreground input would go to it")
            }
            let window = try InputAddressing.window(for: target, at: point, in: directory)
            let userWindow = userPID.flatMap { $0 != target.pid ? desktop.keyWindow(of: $0) : nil }
            let pointer = desktop.pointer()
            defer { giveBack(user: userPID, window: userWindow, pointer: pointer, target: target.pid) }
            if userPID != target.pid || desktop.keyWindow(of: target.pid) != window.windowID {
                guard desktop.activate(target.pid, window: window.windowID, timeoutMs: options.activationTimeoutMs) else {
                    throw HostError(.timeout, "\(directory.name(of: target.pid)) did not come to the front")
                }
                pause(options.settleMs)
            }
            let source = InputEvents.source()
            try body(source)
            return ChannelUse(.foregroundInput, "hid.\(name)")
        }
    }

    func giveBack(user: pid_t?, window: UInt32?, pointer: CGPoint, target: pid_t) {
        desktop.warpPointer(to: pointer)
        guard let user, user != target else { return }
        if desktop.restore(user, window: window, timeoutMs: options.activationTimeoutMs) { return }
        logger.error("Could not give the front back to process \(user) after foreground input")
        ledger?.record(LedgerEntry(kind: .focusChanged, subject: ["pid": .number(Double(target)), "user_pid": .number(Double(user))],
                                   undo: .restoreFocus(pid: user, windowID: window), cleanupByDefault: true))
    }

    // MARK: Events

    func postMouse(_ steps: [MouseStep], button: MouseButton, source: CGEventSource?) throws {
        for step in steps {
            let event = try InputEvents.mouse(step, button: button, source: source)
            event.setIntegerValueField(.mouseEventClickState, value: step.clicks)
            desktop.post(event)
            pause(step.delayMs)
        }
    }

    func postChord(_ chord: KeyChord, source: CGEventSource?) throws {
        var held: CGEventFlags = []
        for (code, flag) in zip(chord.modifiers.keyCodes, ForegroundInput.flags(chord.modifiers)) {
            held.insert(flag)
            desktop.post(try ForegroundInput.modifier(code, flags: held, source: source))
        }
        for down in [true, false] {
            desktop.post(try InputEvents.key(KeyStroke(code: chord.cgKeyCode, flags: held), down: down, source: source))
            pause(8)
        }
        for (code, flag) in zip(chord.modifiers.keyCodes, ForegroundInput.flags(chord.modifiers)).reversed() {
            held.remove(flag)
            desktop.post(try ForegroundInput.modifier(code, flags: held, source: source))
        }
    }

    /// The flag of each modifier key, in `KeyModifiers.keyCodes` order.
    static func flags(_ modifiers: KeyModifiers) -> [CGEventFlags] {
        [(KeyModifiers.command, CGEventFlags.maskCommand), (.shift, .maskShift), (.option, .maskAlternate), (.control, .maskControl)]
            .filter { modifiers.contains($0.0) }.map(\.1)
    }

    static func modifier(_ code: CGKeyCode, flags: CGEventFlags, source: CGEventSource?) throws -> CGEvent {
        let event = try InputEvents.key(KeyStroke(code: code, flags: flags), down: true, source: source)
        event.type = .flagsChanged
        return event
    }
}

/// What foreground input reads and changes on the desktop, injectable for tests.
protocol ForegroundDesktop {
    var screenLocked: Bool { get }
    func isProtected(_ pid: pid_t) -> Bool
    func frontPID() -> pid_t?
    func keyWindow(of pid: pid_t) -> UInt32?
    func pointer() -> CGPoint
    /// Brings the app to the front with `window` raised and key; true once it is in front.
    func activate(_ pid: pid_t, window: UInt32, timeoutMs: Double) -> Bool
    func restore(_ pid: pid_t, window: UInt32?, timeoutMs: Double) -> Bool
    func warpPointer(to point: CGPoint)
    /// Posts at the HID level, as a device would.
    func post(_ event: CGEvent)
}

struct LiveForegroundDesktop: ForegroundDesktop {
    var screenLocked: Bool { ProtectedProcesses.screenLocked }
    func isProtected(_ pid: pid_t) -> Bool { ProtectedProcesses.contains(pid) }
    func frontPID() -> pid_t? { SkyLight.frontPID() ?? NSWorkspace.shared.frontmostApplication?.processIdentifier }
    func keyWindow(of pid: pid_t) -> UInt32? { LiveWindowDirectory().userKeyWindow(of: pid) }
    func pointer() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

    func activate(_ pid: pid_t, window: UInt32, timeoutMs: Double) -> Bool {
        guard FrontApp.bringBack(pid, window: window, timeoutMs: timeoutMs) else { return false }
        // Activation brings the app's own key window; the target may be another of its windows.
        if let element = LiveWindowDirectory.axWindow(window, pid: pid) {
            try? element.perform(kAXRaiseAction)
            try? element.set(kAXMainAttribute, to: kCFBooleanTrue)
        }
        return true
    }

    func restore(_ pid: pid_t, window: UInt32?, timeoutMs: Double) -> Bool {
        FrontApp.bringBack(pid, window: window, timeoutMs: timeoutMs)
    }

    func warpPointer(to point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    func post(_ event: CGEvent) { event.post(tap: .cghidEventTap) }
}
