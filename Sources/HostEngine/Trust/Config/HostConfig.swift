import Foundation
import HostKit
import MacSystem

/// A switch whose value depends on who is calling: remote callers get stricter defaults.
public struct CallerSwitch: Codable, Hashable, Sendable {
    public var local: Bool
    public var remote: Bool

    public init(local: Bool, remote: Bool) {
        self.local = local
        self.remote = remote
    }

    public init(_ both: Bool) { self.init(local: both, remote: both) }

    /// The value for one caller.
    public func allows(_ caller: Caller) -> Bool { caller.kind == .local ? local : remote }
}

/// The host's effective settings: compiled defaults, overlaid by preferences, the user's settings file and
/// managed preferences (see `HostConfigStore` and docs/aero-sdk-config.md).
public struct HostConfig: Equatable, Sendable {
    /// The preferences domain administrators configure through MDM.
    public static let domain = "com.getaero.app"
    /// The domains of the app's earlier bundle IDs, newest first: `com.aero.app` (another developer holds that ID, so
    /// the app moved to `com.getaero.app`) and `com.thirdhand.app` (before the rename to Aero). The user's settings
    /// under the newest one that has any are copied over once (`HostPaths.adoptLegacyPreferences`).
    public static let legacyDomains = ["com.aero.app", "com.thirdhand.app"]
    /// The bundle ID of copies built before the rename to Aero, which keep their state under `Third Hand`.
    public static let thirdHandDomain = "com.thirdhand.app"

    /// When not empty, the only apps the host may observe or act on (bundle ids; a trailing `*` matches a prefix).
    public var allowedApps: [String] = []
    /// Apps the host must never observe or act on (bundle ids; a trailing `*` matches a prefix).
    public var deniedApps: [String] = []
    /// Whether private macOS APIs (SkyLight background input, AX hierarchy reads) may be used at all.
    public var privateAPIsEnabled = true
    /// Raw input tools (click_at, drag, scroll_at, press, type_text); off for remote callers by default.
    public var rawInputToolsEnabled = CallerSwitch(local: true, remote: false)
    /// Shell commands in the host's process group.
    public var shellEnabled = true
    /// AppleScript, JXA, Shortcuts and Safari JavaScript.
    public var scriptingEnabled = true
    /// Directories file writes must stay inside (`~` expands).
    public var fileWriteRoots: [String] = HostConfig.defaultWriteRoots
    /// Risk categories that always need out-of-band approval, even when the task allows them.
    public var approvalRequiredRisks: Set<RiskCategory> = []
    /// Where the hash-chained audit log is written.
    public var auditLogDirectory: String = HostPaths.audit.path
    /// A command that receives each batch of new audit records as JSON lines on stdin; nil for none.
    public var auditExportCommand: [String]?
    /// Record redacted training traces on this Mac. Off by default; traces never leave the Mac.
    public var tracesEnabled = false
    /// Send anonymous usage telemetry. Off by default.
    public var telemetryEnabled = false
    /// Stop running tasks when anyone touches the keyboard or mouse. Off by default: on a person's own Mac the
    /// host works in the background while they keep working. Turn it on for dedicated, unattended agent Macs.
    public var killSwitchOnUserInput = false
    /// The global chord that stops every running task.
    public var killSwitchHotkey = KeyChord(key: "PERIOD", modifiers: [.control, .option, .command])
    /// Tasks allowed to run at once; the rest wait in QUEUED.
    public var maxConcurrentTasks = 2

    public init() {}

    /// The compiled defaults.
    public static let defaults = HostConfig()

    static var defaultWriteRoots: [String] {
        var roots = ["~", "/tmp"]
        let temporary = (NSTemporaryDirectory() as NSString).standardizingPath
        if !temporary.hasPrefix(NSHomeDirectory()) { roots.append(temporary) }
        return roots
    }

    /// Apply settings that are process-wide rather than per call (today: the private API switch).
    public func applyProcessWide() {
        PrivateAPI.enabled = privateAPIsEnabled
    }
}
