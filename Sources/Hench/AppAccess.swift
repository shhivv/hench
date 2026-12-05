import AppKit
import Foundation
import MacScripting

/// Automation (Apple Events) consent for an app Hench works through, asked for once at setup, while the person is at
/// the Mac: Mail for their email, Messages for their texts, Notes for their notes, and Spotify (or Apple's Music,
/// without Spotify) for their music. A request from the
/// phone can't answer macOS's question, so calls to the app fail, or fall back, until it has been answered here.
@MainActor
struct AppAccess {
    let bundleID: String
    let name: String
    /// What it's for, in the row before it's allowed.
    let purpose: String
    /// Where the last answer seen is kept, for when the app isn't running and macOS can't be asked.
    let answerKey: String

    static let mail = AppAccess(bundleID: "com.apple.mail", name: "Mail", purpose: "So Hench can read and send your email",
                                answerKey: "MailAutomationAnswer")
    static let spotify = AppAccess(bundleID: "com.spotify.client", name: "Spotify",
                                   purpose: "So Hench can play and change your music without opening Spotify",
                                   answerKey: "SpotifyAutomationAnswer")
    static let music = AppAccess(bundleID: "com.apple.Music", name: "Music",
                                 purpose: "So Hench can play and change your music without opening Music",
                                 answerKey: "MusicAutomationAnswer")
    static let messages = AppAccess(bundleID: "com.apple.MobileSMS", name: "Messages",
                                    purpose: "So Hench can text people for you, each time you say so",
                                    answerKey: "MessagesAutomationAnswer")
    static let notes = AppAccess(bundleID: "com.apple.Notes", name: "Notes",
                                 purpose: "So Hench can note things down for you, and find your notes",
                                 answerKey: "NotesAutomationAnswer")
    /// The music app to ask about: Spotify where it's installed, Apple's Music otherwise.
    static var musicPlayer: AppAccess { spotify.installedURL != nil ? spotify : music }

    var installedURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    /// What macOS says: read live while the app runs, else the last answer seen.
    func status() -> AutomationConsent.Status {
        var status = AutomationConsent.status(for: .bundleID(bundleID))
        if let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier {
            status = AutomationConsent.status(for: .pid(pid))
        }
        if status == .granted || status == .denied { UserDefaults.standard.set(status.rawValue, forKey: answerKey) }
        else if let known = UserDefaults.standard.string(forKey: answerKey).flatMap(AutomationConsent.Status.init(rawValue:)) { status = known }
        return status
    }

    /// Asks once, if not yet decided. The app is started hidden for the question when it isn't running (macOS can only
    /// ask about a running app) and quit again after.
    func request() async {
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

    /// For the settings row: whether Hench may use the app, and a line saying how it stands.
    func summary() -> (ready: Bool, line: String) {
        guard installedURL != nil else { return (true, "\(name) isn't installed") }
        switch status() {
        case .granted: return (true, "Allowed")
        case .denied: return (false, "Refused. Allow Hench in Privacy & Security › Automation")
        default: return (false, purpose)
        }
    }
}
