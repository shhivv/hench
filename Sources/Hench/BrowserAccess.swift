import AppKit
import Foundation
import MacScripting

/// Automation (Apple Events) consent for the person's browsers, asked for once at setup, while they are at the Mac.
/// Hench uses a browser's own commands (its tabs, opening pages); without consent, the first task that needs them,
/// sent from the phone while nobody is at the Mac, would stop on a system prompt no one sees.
@MainActor
enum BrowserAccess {
    struct Browser: Identifiable, Equatable {
        let bundleID: String
        let name: String
        let url: URL
        var id: String { bundleID }
    }

    /// Browsers that take Apple Events, in the order they are asked about.
    static let known = [
        "com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser", "com.microsoft.edgemac", "com.brave.Browser",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.kagi.kagimacOS",
    ]

    private static let answersKey = "BrowserAutomationAnswers"

    /// The known browsers installed on this Mac.
    static func installed() -> [Browser] {
        known.compactMap { id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            return Browser(bundleID: id, name: name, url: url)
        }
    }

    /// What macOS says about each installed browser: read live when it runs, else the last answer seen.
    static func statuses() -> [(browser: Browser, status: AutomationConsent.Status)] {
        var answers = UserDefaults.standard.dictionary(forKey: answersKey) as? [String: String] ?? [:]
        let result = installed().map { browser -> (Browser, AutomationConsent.Status) in
            var status = AutomationConsent.status(for: .bundleID(browser.bundleID))
            if let pid = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).first?.processIdentifier {
                status = AutomationConsent.status(for: .pid(pid))
            }
            if status == .granted || status == .denied { answers[browser.bundleID] = status.rawValue }
            else if let known = answers[browser.bundleID].flatMap(AutomationConsent.Status.init(rawValue:)) { status = known }
            return (browser, status)
        }
        UserDefaults.standard.set(answers, forKey: answersKey)
        return result
    }

    /// Asks about each installed browser not yet decided. One that isn't running is started hidden for the question
    /// (macOS can only ask about a running app) and quit again after.
    static func request() async {
        for (browser, status) in statuses() where status != .granted && status != .denied {
            var started: NSRunningApplication?
            var running = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).first
            if running == nil {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                configuration.hides = true
                configuration.addsToRecentItems = false
                started = try? await NSWorkspace.shared.openApplication(at: browser.url, configuration: configuration)
                running = started
                for _ in 0..<20 where running?.isFinishedLaunching != true {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
            guard let pid = running?.processIdentifier else { continue }
            NSApp.activate(ignoringOtherApps: true)
            let answer = await AutomationConsent.request(for: .pid(pid))
            Log.info("Automation for \(browser.bundleID): \(answer.rawValue)")
            var answers = UserDefaults.standard.dictionary(forKey: answersKey) as? [String: String] ?? [:]
            if answer == .granted || answer == .denied { answers[browser.bundleID] = answer.rawValue }
            UserDefaults.standard.set(answers, forKey: answersKey)
            started?.terminate()
        }
    }

    /// For the settings row: whether every installed browser is allowed, and a line saying how it stands.
    static func summary() -> (ready: Bool, line: String) {
        let all = statuses()
        guard !all.isEmpty else { return (true, "No browser that takes Apple Events is installed") }
        let allowed = all.filter { $0.status == .granted }.map(\.browser.name)
        let refused = all.filter { $0.status == .denied }.map(\.browser.name)
        if !refused.isEmpty {
            return (false, "\(list(refused)) refused. Allow Hench in Privacy & Security › Automation")
        }
        if allowed.count == all.count { return (true, "\(list(allowed)) allowed") }
        return (false, "So Hench can use your browser while you're away")
    }

    private static func list(_ names: [String]) -> String {
        names.count <= 2 ? names.joined(separator: " and ") : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
