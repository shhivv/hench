import Foundation
import HostKit

/// An app the host must not drive, whatever the task or settings say.
public struct ProtectedTarget: Codable, Hashable, Sendable {
    public var name: String
    /// Bundle ids, compared case-insensitively; a trailing `*` matches a prefix.
    public var bundleIDs: [String]
    /// Process names, for processes that have no bundle id.
    public var processNames: [String]
    /// Whether reading its screen is allowed. Off where the screen itself is secret.
    public var allowObserve: Bool
    public var reason: String

    public init(name: String, bundleIDs: [String], processNames: [String] = [], allowObserve: Bool = true, reason: String) {
        self.name = name; self.bundleIDs = bundleIDs; self.processNames = processNames
        self.allowObserve = allowObserve; self.reason = reason
    }

    /// Whether this rule covers the target.
    public func matches(_ target: PolicyTarget) -> Bool {
        if let bundleID = target.bundleID, bundleIDs.contains(where: { BundlePattern.matches($0, bundleID) }) { return true }
        if let name = target.name, processNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return true }
        return false
    }

    /// The built-in list: terminals, the host itself, security prompts, secret stores and System Settings.
    public static let defaults: [ProtectedTarget] = {
        let terminal = "Terminals run arbitrary commands"
        let prompt = "Security prompts must be answered by a person"
        return [
            ProtectedTarget(name: "Terminal", bundleIDs: ["com.apple.Terminal"], reason: terminal),
            ProtectedTarget(name: "iTerm2", bundleIDs: ["com.googlecode.iterm2"], reason: terminal),
            ProtectedTarget(name: "Ghostty", bundleIDs: ["com.mitchellh.ghostty"], reason: terminal),
            ProtectedTarget(name: "Warp", bundleIDs: ["dev.warp.*"], reason: terminal),
            ProtectedTarget(name: "kitty", bundleIDs: ["net.kovidgoyal.kitty"], reason: terminal),
            ProtectedTarget(name: "Alacritty", bundleIDs: ["org.alacritty", "io.alacritty"], reason: terminal),
            ProtectedTarget(name: "WezTerm", bundleIDs: ["com.github.wez.wezterm"], reason: terminal),
            ProtectedTarget(name: "Hyper", bundleIDs: ["co.zeit.hyper"], reason: terminal),
            ProtectedTarget(name: "Hench", bundleIDs: ["com.getaero.app", "com.aero.app", "com.thirdhand.app"], processNames: ["aero-sdk"],
                            reason: "The host never drives itself"),
            ProtectedTarget(name: "SecurityAgent", bundleIDs: ["com.apple.SecurityAgent"], processNames: ["SecurityAgent"], reason: prompt),
            ProtectedTarget(name: "loginwindow", bundleIDs: ["com.apple.loginwindow"], processNames: ["loginwindow"], reason: prompt),
            ProtectedTarget(name: "Privacy prompts", bundleIDs: ["com.apple.UserNotificationCenter", "com.apple.accessibility.universalAccessAuthWarn"],
                            processNames: ["UserNotificationCenter", "universalAccessAuthWarn", "tccd"], reason: prompt),
            ProtectedTarget(name: "coreautha", bundleIDs: ["com.apple.coreautha", "com.apple.LocalAuthentication.UIAgent"],
                            processNames: ["coreautha", "LocalAuthenticationRemoteService"], reason: prompt),
            ProtectedTarget(name: "CoreServicesUIAgent", bundleIDs: ["com.apple.coreservices.uiagent"], processNames: ["CoreServicesUIAgent"],
                            reason: prompt),
            ProtectedTarget(name: "Keychain Access", bundleIDs: ["com.apple.keychainaccess"], allowObserve: false,
                            reason: "Its screen shows secrets"),
            ProtectedTarget(name: "Passwords", bundleIDs: ["com.apple.Passwords*"], allowObserve: false, reason: "Its screen shows secrets"),
            ProtectedTarget(name: "System Settings", bundleIDs: ["com.apple.systempreferences", "com.apple.Settings*"],
                            reason: "System Settings holds privacy and security controls"),
        ]
    }()
}

/// A path the host must not write (and, for secret stores, not read), whatever `FileWriteRoots` says.
public struct ProtectedPath: Codable, Hashable, Sendable {
    public var path: String
    public var blocksRead: Bool
    public var reason: String

    public init(_ path: String, blocksRead: Bool = false, reason: String) {
        self.path = HostPaths.expand(path); self.blocksRead = blocksRead; self.reason = reason
    }

    /// The built-in list, including the configured audit directory.
    public static func defaults(auditDirectory: String) -> [ProtectedPath] {
        [
            ProtectedPath(HostPaths.supportDirectory.path, reason: "The host's own state, ledgers and audit log"),
            ProtectedPath(auditDirectory, reason: "The audit log"),
            ProtectedPath("~/Library/Preferences/\(HostConfig.domain).plist", reason: "The host's settings"),
            ProtectedPath("~/Library/Keychains", blocksRead: true, reason: "Keychains hold secrets"),
            ProtectedPath("~/.ssh", blocksRead: true, reason: "SSH keys are secrets"),
            ProtectedPath("~/Library/LaunchAgents", reason: "Launch agents run code at login"),
        ]
    }
}

/// Bundle id patterns: exact (case-insensitive) or a prefix ending in `*`.
enum BundlePattern {
    static func matches(_ pattern: String, _ bundleID: String) -> Bool {
        let pattern = pattern.lowercased(), bundleID = bundleID.lowercased()
        if pattern.hasSuffix("*") { return bundleID.hasPrefix(String(pattern.dropLast())) }
        return pattern == bundleID
    }

    static func matchesAny(_ patterns: [String], _ bundleID: String) -> Bool {
        patterns.contains { matches($0, bundleID) }
    }
}
