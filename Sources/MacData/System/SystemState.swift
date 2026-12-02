import CoreGraphics
import Foundation
import HostKit

/// The login session, from the window server.
public struct SessionState: Codable, Hashable, Sendable {
    public var screenLocked: Bool
    /// This session owns the physical screen and keyboard (not switched away from).
    public var onConsole: Bool
    public var loginDone: Bool
    public var userName: String?

    enum CodingKeys: String, CodingKey {
        case screenLocked = "screen_locked", onConsole = "on_console", loginDone = "login_done", userName = "user_name"
    }
}

/// Everything `SystemState` reports, read at one moment.
public struct SystemSnapshot: Codable, Hashable, Sendable {
    public var idleSeconds: Double
    public var session: SessionState
    public var displays: [DisplayInfo]
    public var power: PowerState
    public var focus: FocusState

    enum CodingKeys: String, CodingKey {
        case session, displays, power, focus
        case idleSeconds = "idle_seconds"
    }
}

/// What the Mac is doing: whether the user is at it, the screen is locked, which displays are up, power, and
/// Focus. Reads only; nothing here prompts or needs a permission.
public enum SystemState {
    /// Seconds since the last keyboard, mouse or trackpad input, as the HID system state sees it. Whether the
    /// host's own synthetic input resets it depends on how that input is posted; this has not been measured.
    public static func idleSeconds() -> Double {
        // kCGAnyInputEventType: every kind of input event.
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
    }

    /// Whether the screen is locked and the session is on the console.
    public static func session() -> SessionState {
        let info = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        func flag(_ key: String) -> Bool { (info[key] as? NSNumber)?.boolValue ?? false }
        return SessionState(
            // The window server only sets this key while the screen is locked.
            screenLocked: flag("CGSSessionScreenIsLocked"),
            onConsole: flag("kCGSSessionOnConsoleKey"),
            loginDone: flag("kCGSessionLoginDoneKey"),
            userName: info["kCGSSessionUserNameKey"] as? String
        )
    }

    /// All of it at once.
    public static func snapshot() -> SystemSnapshot {
        SystemSnapshot(idleSeconds: idleSeconds(), session: session(), displays: displays(), power: power(), focus: focus())
    }
}
