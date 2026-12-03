import Darwin
import Foundation
import HostKit

/// Apps the data tier never launches, quits, hides, shows or hands a URL to: Aero itself, terminals
/// (the host never drives them), and the parts of macOS that run the session or its security prompts.
public enum ProtectedApps {
    public static let bundleIDs: Set<String> = [
        "com.getaero.app", "com.aero.app", "com.thirdhand.app",
        "com.apple.Terminal", "com.mitchellh.ghostty", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm",
        "com.apple.loginwindow", "com.apple.dock", "com.apple.finder", "com.apple.SystemUIServer", "com.apple.WindowManager",
        "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.SecurityAgent", "com.apple.UserNotificationCenter",
        "com.apple.coreservices.uiagent", "com.apple.accessibility.universalAccessAuthWarn",
    ]

    /// `protected_target` when the app is protected or is this process.
    public static func check(bundleID: String?, pid: Int32? = nil, action: String) throws {
        if let pid, pid == getpid() {
            throw HostError(.protectedTarget, "The host does not \(action) itself")
        }
        if let bundleID, bundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            throw HostError(.protectedTarget, "The host does not \(action) \(bundleID)", details: ["bundle_id": .string(bundleID)])
        }
    }
}
