import AppKit
import Foundation
import MacScripting

/// Automation (Apple Events) consent for Mail, asked for once at setup, while the person is at the Mac. Aero reads
/// and sends their email through Mail's scripting; a request from the phone can't answer macOS's question, so email
/// calls fail until it has been answered here.
@MainActor
enum MailAccess {
    static let bundleID = "com.apple.mail"
    private static let answerKey = "MailAutomationAnswer"

    static var installedURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    /// What macOS says: read live while Mail runs, else the last answer seen.
    static func status() -> AutomationConsent.Status {
        var status = AutomationConsent.status(for: .bundleID(bundleID))
        if let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier {
            status = AutomationConsent.status(for: .pid(pid))
        }
        if status == .granted || status == .denied { UserDefaults.standard.set(status.rawValue, forKey: answerKey) }
        else if let known = UserDefaults.standard.string(forKey: answerKey).flatMap(AutomationConsent.Status.init(rawValue:)) { status = known }
        return status
    }

    /// Asks once, if not yet decided. Mail is started hidden for the question when it isn't running (macOS can only
    /// ask about a running app) and quit again after.
    static func request() async {
        guard let url = installedURL, status() != .granted, status() != .denied else { return }
        var started: NSRunningApplication?
        var running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        if running == nil {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.hides = true
            configuration.addsToRecentItems = false
            started = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            running = started
            for _ in 0..<20 where running?.isFinishedLaunching != true {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        guard let pid = running?.processIdentifier else { return }
        NSApp.activate(ignoringOtherApps: true)
        let answer = await AutomationConsent.request(for: .pid(pid))
        Log.info("Automation for \(bundleID): \(answer.rawValue)")
        if answer == .granted || answer == .denied { UserDefaults.standard.set(answer.rawValue, forKey: answerKey) }
        started?.terminate()
    }

    /// For the settings row: whether Aero may use Mail, and a line saying how it stands.
    static func summary() -> (ready: Bool, line: String) {
        guard installedURL != nil else { return (true, "Mail isn't installed") }
        switch status() {
        case .granted: return (true, "Allowed")
        case .denied: return (false, "Refused. Allow Hench in Privacy & Security › Automation")
        default: return (false, "So Hench can read and send your email")
        }
    }
}
