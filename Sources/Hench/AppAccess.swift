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
}

/// Every app Hench works through in the background, as one: their browsers, Mail, Messages, Notes and their music app.
/// macOS asks about each separately, and only at the Mac; Hench asks about all that are still undecided in one go.
@MainActor
enum AppsAccess {
    static var apps: [AppAccess] { [.mail, .messages, .notes, .musicPlayer] }

    struct Summary: Equatable {
        /// Every installed one is allowed.
        var ready: Bool
        /// Some still to ask about, and some refused (only System Settings can change those).
        var waiting: [String]
        var refused: [String]
        var line: String
    }

    static func summary() -> Summary {
        var allowed: [String] = [], refused: [String] = [], waiting: [String] = []
        let answers: [(String, AutomationConsent.Status)] = BrowserAccess.statuses().map { ($0.browser.name, $0.status) }
            + apps.filter { $0.installedURL != nil }.map { ($0.name, $0.status()) }
        for (name, status) in answers {
            switch status {
            case .granted: allowed.append(name)
            case .denied: refused.append(name)
            default: waiting.append(name)
            }
        }
        let line: String
        if !refused.isEmpty {
            line = "\(list(refused)) refused: allow Hench in Privacy & Security › Automation"
                + (waiting.isEmpty ? "" : ". Still to allow: \(list(waiting))")
        } else if waiting.isEmpty {
            line = allowed.isEmpty ? "Nothing to allow" : "\(list(allowed)), in the background"
        } else {
            line = "So Hench can use \(list(waiting)) for you in the background, even while you're away"
        }
        return Summary(ready: waiting.isEmpty && refused.isEmpty, waiting: waiting, refused: refused, line: line)
    }

    /// Asks about every app not yet decided, one after another: macOS shows its question for each.
    static func request() async {
        await BrowserAccess.request()
        for app in apps { await app.request() }
    }

    static func list(_ names: [String]) -> String {
        names.count <= 2 ? names.joined(separator: " and ") : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
