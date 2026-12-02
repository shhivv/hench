import CoreGraphics
import Foundation
import HostKit
import MacSystem

/// Which input mechanisms work on this Mac now, for the host's `status` tool.
public struct InputCapabilities: Codable, Hashable, Sendable {
    public var macOS: String
    public var privateAPIsEnabled: Bool
    /// SkyLight posting to one process and window with focus without raise (tier 3).
    public var processInput: Bool
    /// The authentication message Chromium-family apps need before they take background keys.
    public var chromiumKeys: Bool
    /// Bringing an app to the front through the window server when AppKit will not.
    public var windowServerActivation: Bool
    /// The public `CGEvent.postToPid`, used only when an option allows it.
    public var publicPostToPid: Bool
    /// Hardware-level input (tier 4): needs permission to post events.
    public var foregroundInput: Bool
    /// Reading the keyboard and mouse state for the mid-input check: needs Input Monitoring.
    public var userActivity: Bool
    /// Text entry through the clipboard.
    public var paste: Bool
    /// While the screen is locked, accessibility hides windows and foreground input is refused.
    public var screenLocked: Bool
    /// Symbols this macOS lacks, or all of them when private APIs are off.
    public var missing: [String]

    public static func current() -> InputCapabilities {
        let enabled = PrivateAPI.enabled
        let missing = SkyLight.all.filter { !PrivateAPI.isAvailable($0) }
        let postEvents = CGPreflightPostEventAccess()
        return InputCapabilities(
            macOS: MacOS.versionString,
            privateAPIsEnabled: enabled,
            processInput: SkyLight.isAvailable && postEvents,
            chromiumKeys: SkyLight.isAvailable && SkyLight.authenticationAvailable,
            windowServerActivation: PrivateAPI.isAvailable("_SLPSSetFrontProcessWithOptions"),
            publicPostToPid: postEvents,
            foregroundInput: postEvents,
            userActivity: CGPreflightListenEventAccess(),
            paste: true,
            screenLocked: ProtectedProcesses.screenLocked,
            missing: missing
        )
    }

    public var json: JSONValue {
        [
            "macos": .string(macOS), "private_apis_enabled": .bool(privateAPIsEnabled), "process_input": .bool(processInput),
            "chromium_keys": .bool(chromiumKeys), "window_server_activation": .bool(windowServerActivation),
            "public_post_to_pid": .bool(publicPostToPid), "foreground_input": .bool(foregroundInput),
            "user_activity": .bool(userActivity), "paste": .bool(paste), "screen_locked": .bool(screenLocked),
            "missing": .array(missing.map(JSONValue.string)),
        ]
    }
}
