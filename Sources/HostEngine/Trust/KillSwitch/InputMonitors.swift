import CoreGraphics
import Foundation
import HostKit

/// A source of input samples for the kill switch.
protocol InputMonitor: AnyObject {
    func stop()
}

/// A listen-only session event tap on its own thread. It never blocks, changes or drops an event:
/// the callback copies a few fields and returns the event untouched.
final class EventTapMonitor: InputMonitor {
    private let onSample: (InputSample) -> Void
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?

    static let mask: CGEventMask = [CGEventType.keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                    .leftMouseDragged, .rightMouseDragged, .scrollWheel]
        .reduce(0) { $0 | (1 << CGEventMask($1.rawValue)) }

    private init(onSample: @escaping (InputSample) -> Void) { self.onSample = onSample }

    /// A running tap, or nil when the process may not listen to input (no Input Monitoring) or the tap fails.
    /// Checked without prompting: creating a tap without permission could make macOS ask.
    static func start(onSample: @escaping (InputSample) -> Void) -> EventTapMonitor? {
        guard CGPreflightListenEventAccess() else { return nil }
        let monitor = EventTapMonitor(onSample: onSample)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: eventTapCallback,
                                          userInfo: Unmanaged.passUnretained(monitor).toOpaque()) else { return nil }
        monitor.tap = tap
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            monitor.stop()
            return nil
        }
        let ready = DispatchSemaphore(value: 0)
        // Callbacks hold the monitor unretained; the thread keeps it alive until its run loop stops,
        // so no callback can outlive it.
        let thread = Thread {
            monitor.runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "com.thirdhand.host.kill-switch"
        thread.qualityOfService = .userInteractive
        monitor.thread = thread
        thread.start()
        ready.wait()
        return monitor
    }

    deinit { stop() }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop { CFRunLoopStop(runLoop) }
        tap = nil
        runLoop = nil
        thread = nil
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns a slow tap off; turn it back on rather than go blind.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        default:
            onSample(Self.sample(type, event))
        }
    }

    static func sample(_ type: CGEventType, _ event: CGEvent) -> InputSample {
        let kind: InputSample.Kind
        switch type {
        case .keyDown: kind = .keyDown
        case .flagsChanged: kind = .flagsChanged
        case .mouseMoved: kind = .mouseMoved
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .mouseDown
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: kind = .mouseDragged
        case .scrollWheel: kind = .scroll
        default: kind = .other
        }
        let travel = kind == .mouseMoved
            ? hypot(event.getDoubleValueField(.mouseEventDeltaX), event.getDoubleValueField(.mouseEventDeltaY)) : 0
        return InputSample(
            kind: kind,
            userData: event.getIntegerValueField(.eventSourceUserData),
            keyCode: kind == .keyDown ? UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)) : nil,
            modifiers: KeyModifiers(rawValue: event.flags.rawValue).intersection(KillSwitchLogic.modifierMask),
            travel: travel
        )
    }
}

private func eventTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let userInfo {
        Unmanaged<EventTapMonitor>.fromOpaque(userInfo).takeUnretainedValue().handle(type, event)
    }
    return Unmanaged.passUnretained(event)
}

/// The fallback without Input Monitoring: polls how long the HID system has been idle. It cannot see
/// which events were the host's own, so steps that use foreground input pause the kill switch.
final class IdlePollMonitor: InputMonitor {
    private let timer: DispatchSourceTimer
    static let interval: TimeInterval = 0.2

    init(onSample: @escaping (InputSample) -> Void) {
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.thirdhand.host.kill-switch-poll", qos: .userInteractive))
        // ~0 is kCGAnyInputEventType: idle time since any keyboard or mouse event.
        let anyInput = CGEventType(rawValue: ~0) ?? .null
        timer.setEventHandler {
            let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
            if idle < Self.interval { onSample(InputSample(kind: .anyInput, travel: .infinity)) }
        }
        timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval)
        timer.resume()
    }

    deinit { stop() }

    func stop() { timer.cancel() }
}
