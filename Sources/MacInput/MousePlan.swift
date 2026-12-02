import CoreGraphics
import Foundation
import HostKit

/// Integer fields stamped on window-addressed mouse events. The numbers are the window server's; the names
/// are arc-cua's.
enum EventField {
    static let phase: UInt32 = 0
    static let clickState: UInt32 = 1
    static let button: UInt32 = 3
    static let subtype: UInt32 = 7
    static let targetPID: UInt32 = 40
    static let sourceUserData: UInt32 = 42
    static let windowIDs: [UInt32] = [51, 91, 92]
    static let group: UInt32 = 58
}

/// One mouse event of a click or drag, before it is stamped and posted.
struct MouseStep: Equatable {
    var type: CGEventType
    var point: CGPoint
    var phase: Int64
    var clicks: Int64
    /// Pause after posting, in milliseconds.
    var delayMs: Double
    var flags: CGEventFlags = []
}

/// The event streams arc-cua posts for clicks and drags, with its timings.
enum MousePlan {
    /// Where the primer click lands: off every display, so it activates nothing but Chromium's gate.
    static let offscreen = CGPoint(x: -1, y: -1)
    /// Drag moves come at most this far apart: apps recognise a drag from a stream of events past a
    /// small threshold, not from a jump.
    static let dragStep: Double = 12

    /// A stamped move, an off-screen primer click for Chromium's user-activation gate (left button only),
    /// then `count` clicks (1–3) carrying the modifiers. Hardware-level input leaves the primer out: it
    /// would move the real pointer into the screen's corner.
    static func click(at point: CGPoint, button: MouseButton, count: Int, flags: CGEventFlags, primer: Bool = true) -> [MouseStep] {
        let (down, up) = types(button)
        var steps = [MouseStep(type: .mouseMoved, point: point, phase: 2, clicks: 0, delayMs: 15)]
        if button == .left, primer {
            steps.append(MouseStep(type: .leftMouseDown, point: offscreen, phase: 1, clicks: 1, delayMs: 1))
            steps.append(MouseStep(type: .leftMouseUp, point: offscreen, phase: 2, clicks: 1, delayMs: 100))
        }
        let count = max(1, min(count, 3))
        for n in 1...count {
            steps.append(MouseStep(type: down, point: point, phase: 3, clicks: Int64(n), delayMs: 1, flags: flags))
            steps.append(MouseStep(type: up, point: point, phase: 3, clicks: Int64(n), delayMs: n < count ? 80 : 30, flags: flags))
        }
        return steps
    }

    /// Move to the first point, press, drag through the others in steps of at most `dragStep`, release at the last.
    static func drag(_ path: [CGPoint], flags: CGEventFlags) -> [MouseStep] {
        guard let start = path.first, let end = path.last else { return [] }
        var steps = [
            MouseStep(type: .mouseMoved, point: start, phase: 2, clicks: 0, delayMs: 15),
            MouseStep(type: .leftMouseDown, point: start, phase: 3, clicks: 1, delayMs: 50, flags: flags),
        ]
        for (from, to) in zip(path, path.dropFirst()) {
            let count = max(1, Int((hypot(to.x - from.x, to.y - from.y) / dragStep).rounded(.up)))
            for step in 1...count {
                let t = Double(step) / Double(count)
                let at = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
                steps.append(MouseStep(type: .leftMouseDragged, point: at, phase: 3, clicks: 1, delayMs: 8, flags: flags))
            }
        }
        steps.append(MouseStep(type: .leftMouseUp, point: end, phase: 3, clicks: 1, delayMs: 30, flags: flags))
        return steps
    }

    static func types(_ button: MouseButton) -> (down: CGEventType, up: CGEventType) {
        switch button {
        case .left: return (.leftMouseDown, .leftMouseUp)
        case .right: return (.rightMouseDown, .rightMouseUp)
        case .middle: return (.otherMouseDown, .otherMouseUp)
        }
    }

    static func cgButton(_ button: MouseButton) -> CGMouseButton {
        switch button {
        case .left: return .left
        case .right: return .right
        case .middle: return .center
        }
    }

    /// The window server's button number: left 0, right 1, middle 2.
    static func number(_ button: MouseButton) -> Int64 {
        switch button {
        case .left: return 0
        case .right: return 1
        case .middle: return 2
        }
    }
}

/// Building marked events. Every event the host posts carries `InputMarker.userData`, so the kill switch
/// can tell it from the user's own input.
enum InputEvents {
    /// A source with the HID system state, its events marked as the host's.
    static func source() -> CGEventSource? {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = InputMarker.userData
        return source
    }

    static func mark(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: InputMarker.userData)
    }

    static func mouse(_ step: MouseStep, button: MouseButton, source: CGEventSource?) throws -> CGEvent {
        guard let event = CGEvent(mouseEventSource: source, mouseType: step.type, mouseCursorPosition: step.point,
                                  mouseButton: MousePlan.cgButton(button)) else {
            throw HostError.internalError("Cannot create a mouse event")
        }
        // Explicit flags, so a modifier the user holds never changes what the click means.
        event.flags = step.flags
        mark(event)
        return event
    }

    static func key(_ stroke: KeyStroke, down: Bool, source: CGEventSource?) throws -> CGEvent {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: stroke.code, keyDown: down) else {
            throw HostError.internalError("Cannot create a key event")
        }
        event.flags = stroke.flags
        if var text = stroke.text {
            event.keyboardSetUnicodeString(stringLength: text.count, unicodeString: &text)
        }
        mark(event)
        return event
    }

    /// A pixel scroll; positive `dy` shows what is above, positive `dx` what is to the left.
    static func scroll(dx: Double, dy: Double, at point: CGPoint) throws -> CGEvent {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: clamp(dy), wheel2: clamp(dx), wheel3: 0) else {
            throw HostError.internalError("Cannot create a scroll event")
        }
        event.location = point
        mark(event)
        return event
    }

    static func clamp(_ value: Double) -> Int32 {
        Int32(max(Double(Int32.min), min(Double(Int32.max), value.rounded())))
    }
}
