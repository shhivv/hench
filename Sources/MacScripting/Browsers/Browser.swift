import Foundation
import HostKit

/// A browser the host reads and opens tabs in through its scripting dictionary.
public enum Browser: String, Codable, CaseIterable, Sendable {
    case safari
    case chrome

    /// The bundle id events are addressed to.
    public var bundleID: String {
        switch self {
        case .safari: return "com.apple.Safari"
        case .chrome: return "com.google.Chrome"
        }
    }

    /// The name to show the user.
    public var name: String { self == .safari ? "Safari" : "Google Chrome" }

    /// The browser with this bundle id, if it is one the host scripts.
    public init?(bundleID: String) {
        guard let browser = Browser.allCases.first(where: { $0.bundleID.lowercased() == bundleID.lowercased() }) else { return nil }
        self = browser
    }

    // Four-char codes from each browser's sdef.
    static let window: FourCC = "cwin"
    static let id: FourCC = "ID  "
    static let name: FourCC = "pnam"
    static let index: FourCC = "pidx"

    var tabClass: FourCC { self == .safari ? "bTab" : "CrTb" }
    var urlProperty: FourCC { self == .safari ? "pURL" : "URL " }
    /// Safari: `current tab` (a tab). Chrome: `active tab` (a tab).
    var currentTabProperty: FourCC { self == .safari ? "cTab" : "acTa" }

    /// An id as the browser compares it. Cocoa matches unique ids by value and type: Safari's window ids are
    /// integers, Chrome's window and tab ids are text holding digits.
    func idValue(_ id: String) -> AEValue {
        if self == .safari, let number = Int(id) { return .integer(number) }
        return .text(id)
    }

    func window(_ id: Int) -> ObjectSpecifier { .element(Browser.window, .id(idValue(String(id))), of: .application) }
}

/// Which tab: a window (front, by id or by index) and a tab in it (current, by index or, in Chrome, by id).
public struct TabAddress: Hashable, Sendable {
    /// Which window.
    public enum Window: Hashable, Sendable {
        case front
        case id(Int)
        case index(Int)
    }

    /// Which tab in the window.
    public enum Tab: Hashable, Sendable {
        case current
        case index(Int)
        /// Chrome's tab id; Safari tabs have none.
        case id(String)
    }

    public var window: Window
    public var tab: Tab

    /// The current tab of the front window.
    public static let current = TabAddress(window: .front, tab: .current)

    /// Defaults to the current tab of the front window.
    public init(window: Window = .front, tab: Tab = .current) {
        self.window = window
        self.tab = tab
    }

    /// From tool arguments: `window_id` or `window_index`, and `tab_index` or `tab_id`. Omitted parts mean the
    /// front window and its current tab.
    public init(arguments: [String: JSONValue]) throws {
        let args = Arguments(arguments)
        switch (try args.optionalInt("window_id"), try args.optionalInt("window_index")) {
        case (nil, nil): window = .front
        case (let id?, nil): window = .id(id)
        case (nil, let index?):
            guard index > 0 else { throw HostError.invalidArguments("window_index counts from 1") }
            window = .index(index)
        default: throw HostError.invalidArguments("Give window_id or window_index, not both")
        }
        let tabID: String?
        switch args["tab_id"] {
        case nil: tabID = nil
        case .string(let text)?: tabID = text
        case let value? where value.intValue != nil: tabID = String(value.intValue!)
        default: throw HostError.invalidArguments("tab_id must be a string or an integer")
        }
        switch (try args.optionalInt("tab_index"), tabID) {
        case (nil, nil): tab = .current
        case (let index?, nil):
            guard index > 0 else { throw HostError.invalidArguments("tab_index counts from 1") }
            tab = .index(index)
        case (nil, let id?): tab = .id(id)
        default: throw HostError.invalidArguments("Give tab_index or tab_id, not both")
        }
    }

    func windowSpecifier(_ browser: Browser) -> ObjectSpecifier {
        switch window {
        case .front: return .element(Browser.window, .index(1), of: .application)
        case .id(let id): return browser.window(id)
        case .index(let index): return .element(Browser.window, .index(index), of: .application)
        }
    }

    func specifier(_ browser: Browser) throws -> ObjectSpecifier {
        let window = windowSpecifier(browser)
        switch tab {
        case .current: return .property(browser.currentTabProperty, of: window)
        case .index(let index): return .element(browser.tabClass, .index(index), of: window)
        case .id(let id):
            guard browser == .chrome else { throw HostError.invalidArguments("Safari tabs have no id; address them by tab_index") }
            return .element(browser.tabClass, .id(browser.idValue(id)), of: window)
        }
    }
}

/// A browser window and its tabs.
public struct BrowserWindow: Codable, Hashable, Sendable {
    public var id: Int
    /// Front to back, from 1.
    public var index: Int
    public var name: String?
    public var tabs: [BrowserTab]
    public var activeTabIndex: Int?

    enum CodingKeys: String, CodingKey {
        case id, index, name, tabs
        case activeTabIndex = "active_tab_index"
    }
}

/// A tab as the browser reports it.
public struct BrowserTab: Codable, Hashable, Sendable {
    /// Left to right, from 1.
    public var index: Int
    public var url: String?
    public var title: String?
    /// Chrome's tab id; nil in Safari.
    public var id: String?
    public var active: Bool
}

/// A tab opened by `BrowserTabs.open`, with the identifier its ledger entry's `closeTab` undo carries.
public struct OpenedTab: Codable, Hashable, Sendable {
    public var browser: Browser
    public var windowID: Int
    public var tab: BrowserTab
    /// JSON naming the tab, for `BrowserTabs.close(identifier:)`.
    public var identifier: String
    /// The tab was opened in a new window, because the browser had none.
    public var newWindow: Bool

    enum CodingKeys: String, CodingKey {
        case browser, tab, identifier
        case windowID = "window_id", newWindow = "new_window"
    }
}
