import Foundation
import HostKit
import MacSystem

/// Reads Safari's and Chrome's windows and tabs, opens tabs without bringing the browser forward, and
/// closes tabs, all through each browser's scripting dictionary. The browser must be running and the
/// host allowed to automate it; consent is checked silently and never prompted for.
public final class BrowserTabs: Sendable {
    let runner: AppleEventRunner
    let ledger: LedgerRecorder?
    let instance: pid_t?

    /// `runner` should have no ledger of its own: opened and closed tabs are recorded here, as tab changes.
    /// `instance` pins every call to one browser process (a second Chrome with its own profile); otherwise
    /// calls go to the running browser with that bundle id.
    public init(runner: AppleEventRunner = AppleEventRunner(), ledger: LedgerRecorder? = nil, instance: pid_t? = nil) {
        self.runner = runner
        self.ledger = ledger
        self.instance = instance
    }

    /// Every browser window with its tabs (url, title, index; id in Chrome), front to back. Windows without
    /// tabs (Settings, downloads) are left out.
    public func windows(_ browser: Browser, timeout: TimeInterval = 15) async throws -> [BrowserWindow] {
        let op = try operation(browser, timeout)
        var windows: [BrowserWindow] = []
        for (offset, id) in try await windowIDs(op).enumerated() {
            do {
                windows.append(try await window(id: id, index: offset + 1, op))
            } catch let error as HostError where error.code == .scriptError {
                continue
            }
        }
        return windows
    }

    func window(id: Int, index: Int, _ op: Operation) async throws -> BrowserWindow {
        let browser = op.browser
        let urls = try await op.get(BrowserRequests.tabProperty(browser, window: id, browser.urlProperty)).arrayValue ?? []
        let titles = try await op.get(BrowserRequests.tabProperty(browser, window: id, Browser.name)).arrayValue ?? []
        let tabIDs = browser == .chrome ? try await op.get(BrowserRequests.tabProperty(browser, window: id, Browser.id)).arrayValue : nil
        let active = try? await op.get(BrowserRequests.activeIndex(browser, window: id)).intValue
        let name = try? await op.get(BrowserRequests.windowName(browser, id)).stringValue
        let tabs = urls.indices.map { offset in
            BrowserTab(index: offset + 1, url: urls[offset].stringValue, title: titles.indices.contains(offset) ? titles[offset].stringValue : nil,
                       id: tabIDs.flatMap { $0.indices.contains(offset) ? BrowserTabs.idText($0[offset]) : nil }, active: active == offset + 1)
        }
        return BrowserWindow(id: id, index: index, name: name, tabs: tabs, activeTabIndex: active)
    }

    /// Opens `url` in a new tab at the end of a window, leaving the window's current tab and the frontmost
    /// app as they were. Records `tab_opened` with a `closeTab` undo; `keep` leaves it out of cleanup.
    public func open(_ url: URL, in browser: Browser, window: TabAddress.Window = .front, keep: Bool = false,
                     timeout: TimeInterval = 15) async throws -> OpenedTab {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            throw HostError.invalidArguments("Only http and https URLs open in a browser tab here; use the URL channel for \(url.scheme ?? "this URL")")
        }
        let op = try operation(browser, timeout)
        let text = url.absoluteString
        let opened: OpenedTab
        if let windowID = try await resolve(window, op) {
            opened = try await openTab(text, windowID: windowID, op)
        } else {
            guard window == .front else { throw HostError(.notFound, "\(browser.name) has no such window") }
            opened = try await openWindow(text, op)
        }
        var subject: [String: JSONValue] = ["browser": .string(browser.rawValue), "url": .string(text), "window_id": .number(Double(opened.windowID)),
                                            "tab_index": .number(Double(opened.tab.index)), "new_window": .bool(opened.newWindow)]
        if let id = opened.tab.id { subject["tab_id"] = .string(id) }
        if let pid = instance { subject["pid"] = .number(Double(pid)) }
        ledger?.record(LedgerEntry(kind: .tabOpened, subject: subject, undo: .closeTab(app: browser.bundleID, identifier: opened.identifier),
                                   cleanupByDefault: !keep))
        return opened
    }

    func openTab(_ url: String, windowID: Int, _ op: Operation) async throws -> OpenedTab {
        let browser = op.browser
        let before = try await op.get(BrowserRequests.activeIndex(browser, window: windowID)).intValue
        let count = try await op.get(BrowserRequests.countTabs(browser, window: windowID)).intValue ?? 0
        _ = try await op.get(BrowserRequests.makeTab(browser, window: windowID, url: url))
        // Chrome selects the new tab; put the user's tab back in front.
        if let before, let after = try? await op.get(BrowserRequests.activeIndex(browser, window: windowID)).intValue, after != before {
            _ = try await op.get(BrowserRequests.setActiveIndex(browser, window: windowID, to: before))
        }
        return try await describe(url, windowID: windowID, index: count + 1, newWindow: false, op)
    }

    func openWindow(_ url: String, _ op: Operation) async throws -> OpenedTab {
        let browser = op.browser
        _ = try await op.get(BrowserRequests.makeWindow(browser, url: url))
        guard let windowID = try await windowIDs(op).first else { throw HostError(.scriptError, "\(browser.name) made no window") }
        if browser == .chrome {
            _ = try await op.get(BrowserRequests.setURL(browser, tab: BrowserRequests.tab(browser, window: windowID, index: 1), url: url))
        }
        return try await describe(url, windowID: windowID, index: 1, newWindow: true, op)
    }

    /// The new tab as it is now, and the identifier that finds it again.
    func describe(_ url: String, windowID: Int, index: Int, newWindow: Bool, _ op: Operation) async throws -> OpenedTab {
        let browser = op.browser
        let tab = BrowserRequests.tab(browser, window: windowID, index: index)
        let shown = (try? await op.get(.get(.property(browser.urlProperty, of: tab))).stringValue) ?? url
        let id = browser == .chrome ? (try? await op.get(.get(.property(Browser.id, of: tab)))).flatMap(BrowserTabs.idText) : nil
        var identifier: [String: JSONValue] = ["browser": .string(browser.rawValue), "window_id": .number(Double(windowID)),
                                               "index": .number(Double(index)), "url": .string(shown)]
        if let id { identifier["tab_id"] = .string(id) }
        if let pid = instance { identifier["pid"] = .number(Double(pid)) }
        return OpenedTab(browser: browser, windowID: windowID, tab: BrowserTab(index: index, url: shown, title: nil, id: id, active: newWindow),
                         identifier: JSONValue.object(identifier).jsonString(), newWindow: newWindow)
    }

    // MARK: Closing

    /// Closes a tab without asking to save (browsers do not). Recorded as `other` (`tab_closed`), with no undo.
    public func close(_ address: TabAddress, in browser: Browser, timeout: TimeInterval = 15) async throws {
        let op = try operation(browser, timeout)
        let tab = try address.specifier(browser)
        let url = try? await op.get(.get(.property(browser.urlProperty, of: tab))).stringValue
        try await closeTab(tab, op)
        var subject: [String: JSONValue] = ["action": "tab_closed", "browser": .string(browser.rawValue)]
        if let url { subject["url"] = .string(url) }
        ledger?.record(LedgerEntry(kind: .other, subject: subject, undo: nil, cleanupByDefault: false))
    }

    /// Closes the tab an `OpenedTab.identifier` names: the `closeTab` undo. Chrome finds it by id. Safari tabs
    /// have no id, so the tab must still show the page it opened with; otherwise nothing is closed
    /// (`not_found`) rather than risk closing one of the user's tabs.
    public func close(identifier: String, timeout: TimeInterval = 15) async throws {
        let json = try? JSONValue.parse(identifier)
        guard let browser = json?["browser"]?.stringValue.flatMap(Browser.init(rawValue:)), let windowID = json?["window_id"]?.intValue else {
            throw HostError.invalidArguments("Not a tab identifier from BrowserTabs.open")
        }
        let pid = json?["pid"]?.intValue.map { pid_t($0) }
        if let pid, !ScriptSession.isAlive(pid) { throw HostError(.notFound, "The browser that tab was opened in has quit") }
        let op = try operation(browser, timeout, pid: pid)
        if browser == .chrome, let id = json?["tab_id"]?.stringValue {
            try await closeTab(try TabAddress(window: .id(windowID), tab: .id(id)).specifier(browser), op)
            return
        }
        let urls: [JSONValue]
        do {
            urls = try await op.get(BrowserRequests.tabProperty(browser, window: windowID, browser.urlProperty)).arrayValue ?? []
        } catch let error as HostError where error.code == .scriptError {
            throw HostError(.notFound, "The window that tab was opened in is gone", details: ["identifier": .string(identifier)])
        }
        guard let index = BrowserTabs.match(urls.map(\.stringValue), url: json?["url"]?.stringValue, index: json?["index"]?.intValue) else {
            throw HostError(.notFound, "No tab in that window still shows the page it opened with; leaving the tabs alone",
                            details: ["identifier": .string(identifier)])
        }
        try await closeTab(BrowserRequests.tab(browser, window: windowID, index: index), op)
    }

    /// The tab to close among a window's URLs: the recorded index if it still shows the page, else the only
    /// tab that does. Pages compare without scheme, fragment or trailing slash (an http page that redirected
    /// to https still matches).
    static func match(_ urls: [String?], url: String?, index: Int?) -> Int? {
        guard let url else { return nil }
        let wanted = comparable(url)
        let matches = urls.indices.filter { urls[$0].map(comparable) == wanted }.map { $0 + 1 }
        if let index, matches.contains(index) { return index }
        return matches.count == 1 ? matches[0] : nil
    }

    static func comparable(_ url: String) -> String {
        var text = url.split(separator: "#", maxSplits: 1).first.map(String.init) ?? url
        if let range = text.range(of: "://") { text = String(text[range.upperBound...]) }
        while text.hasSuffix("/") { text.removeLast() }
        return text.lowercased()
    }

    func closeTab(_ tab: ObjectSpecifier, _ op: Operation) async throws {
        do {
            _ = try await op.get(BrowserRequests.close(tab))
        } catch let error as HostError where error.code == .scriptError && [-1728, -1719].contains(error.details?["number"]?.intValue) {
            throw HostError(.notFound, "No such tab (it may already be closed)", details: error.details)
        }
    }

    // MARK: Sending

    /// The window's id, or nil when `.front` is asked for and the browser has no window with tabs.
    func resolve(_ window: TabAddress.Window, _ op: Operation) async throws -> Int? {
        switch window {
        case .id(let id): return id
        case .index(let index):
            let ids = try await windowIDs(op)
            guard ids.indices.contains(index - 1) else { throw HostError(.notFound, "\(op.browser.name) has no window \(index)") }
            return ids[index - 1]
        case .front:
            for id in try await windowIDs(op) where (try? await op.get(BrowserRequests.activeIndex(op.browser, window: id)).intValue) != nil {
                return id
            }
            return nil
        }
    }

    func windowIDs(_ op: Operation) async throws -> [Int] {
        // Chrome answers with text ids, Safari with numbers.
        try await op.get(BrowserRequests.windowIDs()).arrayValue?.compactMap { BrowserTabs.idText($0).flatMap { Int($0) } } ?? []
    }

    func operation(_ browser: Browser, _ timeout: TimeInterval, pid: pid_t? = nil) throws -> Operation {
        guard let pid = pid ?? instance else { return Operation(browser: browser, target: .bundleID(browser.bundleID), deadline: Deadline(timeout), runner: runner) }
        guard RunningApps.app(pid)?.bundleIdentifier?.lowercased() == browser.bundleID.lowercased() else {
            throw HostError.invalidArguments("Process \(pid) is not \(browser.name)")
        }
        return Operation(browser: browser, target: .pid(pid), deadline: Deadline(timeout), runner: runner)
    }

    static func idText(_ value: JSONValue) -> String? { value.stringValue ?? value.intValue.map(String.init) }

    /// One call's browser, target process and deadline, shared by the several events it sends.
    struct Operation: Sendable {
        let browser: Browser
        let target: AETarget
        let deadline: Deadline
        let runner: AppleEventRunner

        func get(_ request: AppleEventRequest) async throws -> JSONValue {
            try await runner.send(request, to: target, timeout: try deadline.left()).value
        }
    }
}

/// One deadline across the several events an operation sends.
struct Deadline: Sendable {
    let end: Date
    let timeout: TimeInterval
    init(_ timeout: TimeInterval) { self.timeout = timeout; end = Date() + timeout }

    func left() throws -> TimeInterval {
        let left = end.timeIntervalSinceNow
        guard left > 0.05 else { throw HostError(.timeout, "The browser did not finish within \(ScriptErrors.formatted(timeout)) s") }
        return min(left, AppleEventRunner.maxTimeout)
    }
}
