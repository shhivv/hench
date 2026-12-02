import Foundation
import HostKit

/// One input event as the kill switch sees it, from the event tap, the idle poll or a test.
public struct InputSample: Equatable, Sendable {
    /// The sort of input.
    public enum Kind: String, Sendable {
        case keyDown = "key_down"
        case flagsChanged = "flags_changed"
        case mouseMoved = "mouse_moved"
        case mouseDown = "mouse_down"
        case mouseDragged = "mouse_dragged"
        case scroll
        /// Some input happened, kind unknown (the idle-time poll).
        case anyInput = "any_input"
        case other
    }

    public var kind: Kind
    /// `eventSourceUserData`: `InputMarker.userData` on the host's own events.
    public var userData: Int64
    public var keyCode: UInt16?
    public var modifiers: KeyModifiers
    /// How far the pointer moved, in points, for mouse moves.
    public var travel: Double
    /// Monotonic milliseconds (`HostClock.nowMs`).
    public var atMs: Double

    public init(kind: Kind, userData: Int64 = 0, keyCode: UInt16? = nil, modifiers: KeyModifiers = [], travel: Double = 0,
                atMs: Double = HostClock.nowMs()) {
        self.kind = kind; self.userData = userData; self.keyCode = keyCode; self.modifiers = modifiers
        self.travel = travel; self.atMs = atMs
    }
}

/// Why the kill switch tripped.
public struct KillSwitchTrip: Codable, Equatable, Sendable {
    /// What made the switch trip.
    public enum Reason: String, Codable, Sendable {
        case hotkey
        case userInput = "user_input"
        case manual
    }

    public var reason: Reason
    /// The kind of input that tripped it.
    public var input: String?
    public var atMs: Int64

    public init(reason: Reason, input: String? = nil, atMs: Int64 = HostClock.epochMs()) {
        self.reason = reason; self.input = input; self.atMs = atMs
    }

    /// The error running tasks stop with.
    public var error: HostError {
        switch reason {
        case .hotkey: return HostError(.killed, "Stopped by the kill-switch hotkey")
        case .userInput: return HostError(.killed, "Stopped because someone used the keyboard or mouse")
        case .manual: return HostError(.killed, "Stopped by the kill switch")
        }
    }

    enum CodingKeys: String, CodingKey {
        case reason, input
        case atMs = "at_ms"
    }
}

/// What the kill switch did with one input sample.
public enum KillSwitchDecision: Equatable, Sendable {
    case trip(KillSwitchTrip.Reason)
    case ignore(IgnoreReason)

    /// Why a sample did not trip the switch.
    public enum IgnoreReason: String, Sendable {
        /// The host's own marked input.
        case ownInput = "own_input"
        /// `KillSwitchOnUserInput` is off.
        case disabled
        /// No task is running.
        case disarmed
        /// A step is deliberately using foreground input.
        case paused
        /// Just after a pause, while the host's own input may still be arriving.
        case grace
        /// A pointer twitch too small to be someone reaching for the mouse.
        case jitter
        /// Already tripped a moment ago.
        case debounced
    }
}

/// Kill-switch tuning. The defaults suit people; tests shorten the times.
public struct KillSwitchSettings: Equatable, Sendable {
    public var onUserInput: Bool
    public var hotkey: KeyChord
    /// After a trip, further trips are ignored this long.
    public var debounce: TimeInterval
    /// After a pause ends, user input is ignored this long.
    public var resumeGrace: TimeInterval
    /// Pointer moves shorter than this (points) are ignored.
    public var minPointerTravel: Double

    public init(onUserInput: Bool = true, hotkey: KeyChord = HostConfig.defaults.killSwitchHotkey, debounce: TimeInterval = 1,
                resumeGrace: TimeInterval = 0.3, minPointerTravel: Double = 4) {
        self.onUserInput = onUserInput; self.hotkey = hotkey; self.debounce = debounce
        self.resumeGrace = resumeGrace; self.minPointerTravel = minPointerTravel
    }

    public init(config: HostConfig) {
        self.init(onUserInput: config.killSwitchOnUserInput, hotkey: config.killSwitchHotkey)
    }
}
