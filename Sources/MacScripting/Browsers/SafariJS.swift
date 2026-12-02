import Foundation
import HostKit

/// Runs JavaScript in a Safari tab with `do JavaScript`.
///
/// Safari refuses `do JavaScript` unless the user has turned on Settings > Developer > "Allow JavaScript from
/// Apple Events". The host never changes that setting, and does not read it from Safari's preferences
/// (they are in Safari's container, and reading them would ask the user for access to another app's data).
/// Safari's refusal is the check: it comes back before any JavaScript runs, and becomes a `consent_required`
/// error saying where to turn the setting on.
public final class SafariJS: Sendable {
    let runner: AppleEventRunner

    /// Sends through `runner`, whose ledger records each run as `script_run`.
    public init(runner: AppleEventRunner = AppleEventRunner()) {
        self.runner = runner
    }

    /// The script's value as JSON (strings, numbers, booleans, arrays and objects come back as such;
    /// `undefined` is null). Safari must be running and the host allowed to automate it.
    public func run(_ javaScript: String, in tab: TabAddress = .current, timeout: TimeInterval = 30) async throws -> ScriptResult {
        let request = BrowserRequests.safariJavaScript(javaScript, in: try tab.specifier(.safari))
        do {
            var result = try await runner.send(request, to: .bundleID(Browser.safari.bundleID), timeout: timeout)
            result.channel = ChannelUse(.scripting, "safari_js")
            return result
        } catch let error as HostError {
            throw SafariJS.map(error)
        }
    }

    /// Whether "Allow JavaScript from Apple Events" is on, found by running `void 0` (which reads and changes
    /// nothing) in the tab.
    public func isAllowed(in tab: TabAddress = .current, timeout: TimeInterval = 10) async throws -> Bool {
        do {
            _ = try await run("void 0", in: tab, timeout: timeout)
            return true
        } catch let error as HostError where error.details?["setting"] == JSONValue.string(SafariJS.setting) {
            return false
        }
    }

    static let setting = "allow_javascript_from_apple_events"

    /// Safari's refusal, recognised by its message (English; other languages keep Safari's own message).
    static func map(_ error: HostError) -> HostError {
        let text = (error.message + " " + (error.details?["message"]?.stringValue ?? "")).lowercased()
        guard error.code == .scriptError, text.contains("javascript from apple events") else { return error }
        var details = error.details ?? [:]
        details["setting"] = .string(setting)
        details["where"] = "Safari > Settings > Developer > Allow JavaScript from Apple Events"
        return HostError(.consentRequired,
                         "Safari's \"Allow JavaScript from Apple Events\" is off. The user can turn it on in Safari > Settings > Developer; the host does not change it.",
                         details: details)
    }
}
