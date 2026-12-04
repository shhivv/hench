import CoreServices
import Foundation
import HostEngine
import HostKit
import MacScripting

/// Which browser Hench uses for websites. Theirs to choose: Hench asks the first time a task needs a site, and keeps
/// the answer when they say to always use it (`choose_browser`); Settings changes it.
public enum WebBrowserChoice: String, Sendable, CaseIterable {
    /// Ask the first time a task needs a site.
    case ask
    /// Hench's own browser: works while their computer is locked; they sign in from their iPhone.
    case hench
    /// Their own default browser, in its window: already signed in, but only while their computer is unlocked (while
    /// it's locked, Hench's browser for sites that need no sign-in). The default, since they're signed in there.
    case theirs

    /// The app's preference key.
    public static let key = "WebBrowserChoice"

    public static func current(_ defaults: UserDefaults = .standard) -> WebBrowserChoice {
        defaults.string(forKey: key).flatMap(WebBrowserChoice.init(rawValue:)) ?? .theirs
    }

    public static func save(_ choice: WebBrowserChoice, to defaults: UserDefaults = .standard) {
        defaults.set(choice.rawValue, forKey: key)
    }
}

/// Their default browser: the app macOS opens web links in.
public struct DefaultBrowser: Sendable, Equatable {
    public var name: String
    public var bundleID: String

    public init(name: String, bundleID: String) {
        self.name = name; self.bundleID = bundleID
    }

    /// Whether Hench opens and reads its tabs through its scripting (`browser_open_tab`, `browser_tabs`); otherwise
    /// `open_url` opens a page in it.
    public var hasTabTools: Bool { Browser(bundleID: bundleID) != nil }

    public static func current() -> DefaultBrowser? {
        guard let page = URL(string: "https://example.com"),
              let app = LSCopyDefaultApplicationURLForURL(page as CFURL, .all, nil)?.takeRetainedValue() as URL?,
              let bundle = Bundle(url: app), let bundleID = bundle.bundleIdentifier else { return nil }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? app.deletingPathExtension().lastPathComponent
        return DefaultBrowser(name: name, bundleID: bundleID)
    }
}

/// The `choose_browser` operation: once they've said which browser to always use for websites, the planner keeps it.
/// Only the Hench app offers it.
public enum BrowserChoiceOperation {
    public static let name = "choose_browser"

    /// `suite`: the defaults it keeps the choice in, by name (tests); the app's own when nil.
    public static func register(_ registry: OperationRegistry, suite: String? = nil) {
        registry.register(OperationSpec(
            name: name, title: "Remember which browser to use",
            description: """
            Only once they've told you which browser to always use for websites: browser is hench (Hench's browser) \
            or theirs (their own browser, in its window). Not for a one-time answer: then use it for this task only, \
            and ask again next time.
            """,
            inputSchema: Schema.object([
                "browser": Schema.string("hench or theirs"),
            ], required: ["browser"]),
            opClass: .data, group: .system, idempotent: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: name, opClass: .data, args: args.values))
            let value = try args.string("browser").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let choice = WebBrowserChoice(rawValue: value), choice != .ask else {
                throw HostError(.invalidArguments, "browser is hench or theirs.")
            }
            WebBrowserChoice.save(choice, to: suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard)
            return OperationResult([
                "saved": .string(choice.rawValue),
                "next": "Kept: use it for websites from now on. They can change it in Hench's settings on their computer.",
            ], channel: ChannelUse(.data, "browser_choice"))
        }
    }
}
