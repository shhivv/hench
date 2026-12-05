import AppKit
import Foundation
import HostKit
import MacSystem

/// The Mail app on this Mac, through its scripting dictionary. Scripts run in the host's process (which holds the
/// Automation permission for Mail) with `AppleEventRunner`: each has a timeout, and none may make macOS ask the
/// person anything, so a call fails with a clear error instead of stopping on a prompt nobody sees.
public final class MailApp: MailScripting {
    public static let bundleID = "com.apple.mail"

    let runner: AppleEventRunner
    /// Messages a search looks at per mailbox before choosing the newest.
    let cap: Int

    public init(runner: AppleEventRunner = AppleEventRunner(), cap: Int = 200) {
        self.runner = runner
        self.cap = cap
    }

    public func availability() -> MailAvailability {
        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) != nil
        let pid = RunningApps.running(bundleID: Self.bundleID).first?.processIdentifier
        let status = pid.map { AutomationConsent.status(for: .pid($0)) } ?? AutomationConsent.status(for: .bundleID(Self.bundleID))
        let control: MailAvailability.Control
        switch status {
        case .granted: control = .allowed
        case .denied: control = .refused
        case .wouldPrompt: control = .notAsked
        case .notRunning, .unknown: control = .unknown
        }
        return MailAvailability(installed: installed, running: pid != nil, control: control)
    }

    public func launch() async throws {
        if let running = RunningApps.running(bundleID: Self.bundleID).first, running.isFinishedLaunching { return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else { throw MailFailure.notInstalled }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        let app: NSRunningApplication
        do {
            app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        } catch {
            throw HostError(.appNotRunning, "Mail didn't open: \(error.localizedDescription)")
        }
        // Mail answers scripts once it has finished launching; there is nothing to wait on but polling (at most 15 s).
        for _ in 0..<60 where !app.isFinishedLaunching {
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        HostLog.logger("mail").info("Started Mail for an email request")
    }

    public func inboxUnreadCount() async throws -> Int? {
        try await run(MailScripts.unreadCount, timeout: 10).intValue
    }

    public func accounts() async throws -> [MailAccount] {
        MailScripts.accounts(from: try await run(MailScripts.accounts, timeout: 30))
    }

    public func search(_ search: MailSearch) async throws -> MailSearchResult {
        // Measured from now when the script starts, a second early so nothing at the boundary is missed.
        let seconds = Int(Date().timeIntervalSince(search.since).rounded(.up)) + 1
        let answer = try await run(MailScripts.search(search, cutoffSeconds: seconds, cap: cap), timeout: 60)
        let messages = (answer[0]?.arrayValue ?? []).compactMap { MailScripts.envelope(from: $0, snippetLength: search.snippetLength) }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        return MailSearchResult(messages: Array(messages.prefix(search.limit)),
                                more: answer[1]?.boolValue == true || messages.count > search.limit)
    }

    public func message(_ id: MailMessageID, bodyLimit: Int) async throws -> MailMessage {
        let answer = try await run(MailScripts.read(id, body: bodyLimit > 0), timeout: 30, message: id)
        guard let message = MailScripts.message(from: answer, id: id, bodyLimit: bodyLimit) else {
            throw HostError(.scriptError, "Mail's answer about the email didn't read as expected.")
        }
        return message
    }

    public func compose(_ mail: OutgoingMail, send: Bool) async throws {
        _ = try await run(MailScripts.compose(mail, send: send), timeout: 60)
    }

    public func reply(to id: MailMessageID, body: String, replyAll: Bool, send: Bool) async throws {
        _ = try await run(MailScripts.reply(to: id, body: body, replyAll: replyAll, send: send), timeout: 60, message: id)
    }

    func run(_ source: String, timeout: TimeInterval, message: MailMessageID? = nil) async throws -> JSONValue {
        do {
            return try await runner.run(source, language: .appleScript, target: .bundleID(Self.bundleID), timeout: timeout).value
        } catch {
            throw Self.explain(HostError.from(error), timeout: timeout, message: message)
        }
    }

    /// A failure as the person should hear it: what went wrong with Mail and what to do.
    static func explain(_ error: HostError, timeout: TimeInterval, message: MailMessageID? = nil) -> HostError {
        switch error.details?["number"]?.intValue {
        case MailScripts.Failure.noAccounts.rawValue: return MailFailure.noAccounts
        case MailScripts.Failure.messageGone.rawValue:
            return message.map(MailFailure.messageGone) ?? HostError(.notFound, "That email isn't where it was any more. Search again for it.")
        case MailScripts.Failure.notSent.rawValue:
            return HostError(.commandFailed, "Mail didn't send the message. Mail on the computer says what went wrong.")
        case -1743: return MailFailure.notAllowed
        case -1744: return MailFailure.notAsked
        case -1728:
            return HostError(.notFound, "Mail has no such account or mailbox (\(error.message)). email_status lists them.", details: error.details)
        default: break
        }
        switch error.code {
        case .consentRequired, .permissionDenied:
            return error.details?["consent"]?.stringValue == "denied" ? MailFailure.notAllowed : MailFailure.notAsked
        case .timeout: return MailFailure.timedOut(timeout)
        case .appNotRunning: return HostError(.appNotRunning, "Mail isn't running (it may have quit). Try again.")
        case .scriptError: return HostError(.scriptError, "Mail couldn't do that: \(error.message)", details: error.details)
        default: return error
        }
    }
}
