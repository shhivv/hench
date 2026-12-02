import CoreGraphics
import HostKit

public extension HostError.Code {
    /// The user is in the middle of input; foreground input waits its turn.
    static let userBusy: HostError.Code = "user_busy"
}

/// Tells whether the user is in the middle of input, so foreground input never fights them for the
/// keyboard or the pointer.
public protocol UserActivityProbe: Sendable {
    /// Why the user counts as busy now, or nil when they are idle.
    func busyReason() -> String?
}

/// Reads the HID system state: a held modifier or mouse button, a recent keystroke, a moving pointer.
/// It cannot tell the host's own hardware-level events from the user's, so it is asked before acting only;
/// the kill switch, which sees `InputMarker`, stops an action already under way.
public struct HIDUserActivity: UserActivityProbe {
    /// A keystroke this recent means the user is typing.
    public var typingQuietSeconds: Double
    /// Pointer movement this recent means the user is using the mouse.
    public var pointerQuietSeconds: Double

    public init(typingQuietSeconds: Double = 1.0, pointerQuietSeconds: Double = 0.5) {
        self.typingQuietSeconds = typingQuietSeconds
        self.pointerQuietSeconds = pointerQuietSeconds
    }

    public func busyReason() -> String? {
        let state = CGEventSourceStateID.hidSystemState
        if !CGEventSource.flagsState(state).intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]).isEmpty {
            return "a modifier key is held"
        }
        if [CGMouseButton.left, .right, .center].contains(where: { CGEventSource.buttonState(state, button: $0) }) {
            return "a mouse button is held"
        }
        if CGEventSource.secondsSinceLastEventType(state, eventType: .keyDown) < typingQuietSeconds {
            return "the user is typing"
        }
        let pointer = [CGEventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(state, eventType: $0) }.min() ?? .infinity
        if pointer < pointerQuietSeconds { return "the user is moving the pointer" }
        return nil
    }
}

/// A probe from a closure, for callers with their own view of the user (the kill switch's event tap).
public struct UserActivityHook: UserActivityProbe {
    let body: @Sendable () -> String?
    public init(_ body: @escaping @Sendable () -> String?) { self.body = body }
    public func busyReason() -> String? { body() }
}
