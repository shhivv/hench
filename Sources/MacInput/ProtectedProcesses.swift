import AppKit
import Foundation
import HostKit

/// Security UI the host never sends input or focus changes to: the login window (also the lock screen),
/// authorization prompts, the screen saver and system alerts such as privacy prompts.
public enum ProtectedProcesses {
    public static let bundleIDs: Set<String> = [
        "com.apple.loginwindow", "com.apple.SecurityAgent", "com.apple.ScreenSaver.Engine",
        "com.apple.UserNotificationCenter", "com.apple.coreautha",
    ]

    /// Whether `pid` is security UI.
    public static func contains(_ pid: pid_t) -> Bool {
        guard let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return false }
        return bundleIDs.contains(id)
    }

    /// Refuses input addressed to security UI.
    static func refuse(_ pid: pid_t) throws {
        guard contains(pid) else { return }
        throw HostError(.protectedTarget, "The host never sends input to security prompts or the login window",
                        details: ["pid": .number(Double(pid))])
    }

    /// Whether the login session's screen is locked, when the window server says so.
    public static var screenLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }
}
