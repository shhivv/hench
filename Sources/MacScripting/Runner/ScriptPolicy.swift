import Foundation
import HostKit

/// An OSA language the runner compiles.
public enum ScriptLanguage: String, Codable, CaseIterable, Sendable {
    case appleScript = "applescript"
    /// JavaScript for Automation.
    case javaScript = "javascript"

    var osaName: String { self == .appleScript ? "AppleScript" : "JavaScript" }
    var mechanism: String { self == .appleScript ? "applescript" : "jxa" }
}

/// What scripts and events may do beyond sending Apple Events to apps that have consented.
public struct ScriptPolicy: Hashable, Sendable, Codable {
    /// Let scripts run `do shell script`. Off by default: the host's own shell channel runs commands in
    /// its process group and records them; a script's shell would bypass that.
    public var allowShell: Bool
    /// Let scripts show dialogs (display dialog, choose file…) and let target apps interact with the user
    /// (a save sheet in reply to `close`). Off by default: the host works without taking the user's attention.
    public var allowUserInteraction: Bool
    /// Send to apps whose Automation consent is undecided, which shows the system prompt. Off by default:
    /// such sends fail with `consent_required` before anything is sent.
    public var allowConsentPrompt: Bool

    /// Everything off unless asked for.
    public init(allowShell: Bool = false, allowUserInteraction: Bool = false, allowConsentPrompt: Bool = false) {
        self.allowShell = allowShell
        self.allowUserInteraction = allowUserInteraction
        self.allowConsentPrompt = allowConsentPrompt
    }

    enum CodingKeys: String, CodingKey {
        case allowShell = "allow_shell", allowUserInteraction = "allow_user_interaction", allowConsentPrompt = "allow_consent_prompt"
    }

    /// Standard Additions commands that put up modal UI in the host's own process.
    static let interactiveCommands: Set<String> = [
        "sysodlog", "sysodisA", "gtqpchlt", "sysostdf", "sysonwfl", "sysostfl", "sysoppcb", "sysochcl", "sysochra", "sysochur",
    ]
    static let shellCommand = "sysoexec"
}

/// The outcome of a script or event.
public struct ScriptResult: Hashable, Sendable {
    /// The script's result or the event's direct result, as JSON.
    public var value: JSONValue
    /// `applescript`, `jxa` or `apple_event`, at the scripting tier.
    public var channel: ChannelUse
    public var elapsedMs: Double

    public init(value: JSONValue, channel: ChannelUse, elapsedMs: Double) {
        self.value = value
        self.channel = channel
        self.elapsedMs = elapsedMs
    }

    /// The result for a tool response: value, channel, tier and time.
    public var json: JSONValue {
        ["value": value, "channel": .string(channel.mechanism), "tier": .string(channel.tier.name), "elapsed_ms": .number(elapsedMs)]
    }
}
