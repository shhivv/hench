import Foundation
import HostKit
import MacAX
import MacData
import MacScripting
import MacSystem

/// Checks that look at the Mac again, independently of the step that acted: is the app running, is the window there,
/// does the element now show the value, is the menu item checked, what is on the clipboard, in a setting, in the
/// browser's address bar, on screen. They only read; none runs scripts or commands, so a check can never do what
/// the policy would refuse a step.
enum MacChecks {
    static func register(on host: ActionHost) {
        let registry = host.checks, driver = host.driver
        registry.register("app_running", CheckClosure { _, args, _ in try appRunning(args) })
        registry.register("window_exists", CheckClosure { _, args, _ in try await windowExists(args, driver) })
        registry.register("element_exists", CheckClosure { _, args, _ in try await elementExists(args, driver) })
        registry.register("element_value", CheckClosure { _, args, _ in try await elementValue(args, driver) })
        registry.register("menu_checked", CheckClosure { _, args, _ in try await menuChecked(args, driver) })
        registry.register("text_visible", CheckClosure { _, args, _ in try await textVisible(args, driver) })
        registry.register("clipboard_equals", CheckClosure { _, args, _ in try clipboard(args) })
        registry.register("defaults_equals", CheckClosure { _, args, _ in try defaults(args) })
        registry.register("url_matches", CheckClosure { _, args, _ in try await url(args) })
    }

    /// `{"app" | "bundle_id" | "pid", "running": true, "frontmost": bool?}`.
    static func appRunning(_ args: Arguments) throws -> CheckOutcome {
        let wanted = try args.bool("running", default: true)
        let found: AppInfo?
        if let pid = try args.optionalInt("pid") { found = RunningApps.info(Int32(pid)) }
        else if let id = try args.optionalString("bundle_id") { found = RunningApps.running(bundleID: id).first.flatMap(RunningApps.info) }
        else { found = RunningApps.find(try args.string("app")) }
        var observed: [String: JSONValue] = ["running": .bool(found != nil)]
        if let found { observed["pid"] = .number(Double(found.pid)); observed["frontmost"] = .bool(found.frontmost) }
        var passed = (found != nil) == wanted
        if passed, wanted, let frontmost = args["frontmost"]?.boolValue { passed = found?.frontmost == frontmost }
        return CheckOutcome(passed: passed, observed: .object(observed), channel: ChannelUse(.data, "workspace"))
    }

    /// `{"app" | "pid", "title": …? | "title_contains": …?, "exists": true}`.
    static func windowExists(_ args: Arguments, _ driver: DesktopDriver) async throws -> CheckOutcome {
        let wanted = try args.bool("exists", default: true)
        let title = try args.optionalString("title"), contains = try args.optionalString("title_contains")
        guard let app = try? Support.runningApp(args) else {
            return CheckOutcome(passed: !wanted, observed: ["running": false], message: "The app is not running")
        }
        let windows = try await Blocking.run { try driver.windows(pid: app.pid) }
        let matching = windows.filter { window in
            if let title, window.title.compare(title, options: [.caseInsensitive]) != .orderedSame { return false }
            if let contains, window.title.range(of: contains, options: [.caseInsensitive]) == nil { return false }
            return true
        }
        return CheckOutcome(passed: matching.isEmpty != wanted, observed: ["titles": .array(windows.prefix(20).map { .string($0.title) })],
                            channel: ChannelUse(.accessibility, "ax.windows"))
    }

    /// The elements a selector picks in a fresh read of the app's window.
    static func select(_ args: Arguments, _ driver: DesktopDriver) async throws -> (selected: [Element], snapshot: Snapshot) {
        let app = try Support.runningApp(args)
        guard let selectorValue = args["selector"] else { throw HostError.invalidArguments("selector is required") }
        let selector = try selectorValue.decode(ElementSelector.self)
        let window = try args.optionalInt("window_id").map { UInt32($0) }
        let snapshot = try await Blocking.run { try driver.observe(pid: app.pid, windowID: window) }
        return (selector.select(in: snapshot.elements), snapshot)
    }

    /// `{"app" | "pid", "window_id"?, "selector": {role, name, name_contains, value, …}, "exists": true, "count": n?}`.
    static func elementExists(_ args: Arguments, _ driver: DesktopDriver) async throws -> CheckOutcome {
        let wanted = try args.bool("exists", default: true)
        let (selected, snapshot) = try await select(args, driver)
        var passed = selected.isEmpty != wanted
        if passed, let count = try args.optionalInt("count") { passed = selected.count == count }
        return CheckOutcome(passed: passed, observed: ["count": .number(Double(selected.count)), "window": .string(snapshot.window),
                                                       "first": selected.first?.compact ?? .null],
                            channel: ChannelUse(.accessibility, "ax.observe"))
    }

    /// `{"app" | "pid", "window_id"?, "selector", "equals" | "contains" | "regex"}`: the first selected element's value
    /// (its name when it has none).
    static func elementValue(_ args: Arguments, _ driver: DesktopDriver) async throws -> CheckOutcome {
        let (selected, _) = try await select(args, driver)
        guard let element = selected.first else {
            return CheckOutcome(passed: false, observed: ["count": 0], message: "No element matches the selector")
        }
        let text = element.value.map { $0.stringValue ?? $0.jsonString() } ?? element.name
        return CheckOutcome(passed: try compare(text, args), observed: ["value": .string(String(text.prefix(500))), "element": element.compact],
                            channel: ChannelUse(.accessibility, "ax.observe"))
    }

    /// `{"app" | "pid", "path": "View > Show Sidebar" | [...], "checked": true}`.
    static func menuChecked(_ args: Arguments, _ driver: DesktopDriver) async throws -> CheckOutcome {
        let app = try Support.runningApp(args)
        guard let pathValue = args["path"] else { throw HostError.invalidArguments("path is required") }
        let path = try MenuPath.parse(pathValue)
        let wanted = try args.bool("checked", default: true)
        let commands = try await Blocking.run { try driver.commands(pid: app.pid, query: path.last) }
        guard let command = commands.first(where: { $0.path.map { $0.lowercased() } == path.map { $0.lowercased() } }) else {
            return CheckOutcome(passed: false, observed: ["found": false], message: "\(path.joined(separator: " > ")) is not in the menus")
        }
        return CheckOutcome(passed: command.checked == wanted, observed: ["checked": .bool(command.checked), "enabled": .bool(command.enabled)],
                            channel: ChannelUse(.accessibility, "ax.menus"))
    }

    /// `{"app" | "pid", "window_id"?, "text", "visible": true}`: read from the window's pixels with Vision.
    static func textVisible(_ args: Arguments, _ driver: DesktopDriver) async throws -> CheckOutcome {
        let app = try Support.runningApp(args)
        let text = try args.string("text"), wanted = try args.bool("visible", default: true)
        let read = try await driver.readText(pid: app.pid, windowID: try args.optionalInt("window_id").map { UInt32($0) }, snapshot: nil,
                                             fast: false, ledger: nil)
        let found = read.lines.first { $0.text.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        return CheckOutcome(passed: (found != nil) == wanted, observed: ["line": found.map { .string($0.text) } ?? .null,
                                                                         "lines": .number(Double(read.lines.count))],
                            channel: ChannelUse(.vision, "vision.ocr"))
    }

    /// `{"equals" | "contains" | "regex"}` against the clipboard's text.
    static func clipboard(_ args: Arguments) throws -> CheckOutcome {
        let text = try Clipboard().readText() ?? ""
        return CheckOutcome(passed: try compare(text, args), observed: ["text": .string(String(text.prefix(200)))], channel: ChannelUse(.data, "pasteboard"))
    }

    /// `{"domain", "key", "expected"}`: the preference's value, compared as JSON (`null` when it is not set).
    static func defaults(_ args: Arguments) throws -> CheckOutcome {
        let value = try Defaults().read(domain: try args.string("domain"), key: try args.string("key")) ?? .null
        let expected = args["expected"] ?? .null
        return CheckOutcome(passed: value == expected || numericallyEqual(value, expected), observed: ["value": value], channel: ChannelUse(.data, "defaults"))
    }

    /// `{"browser": "safari" | "chrome", "pid"?, "equals" | "contains" | "regex"}` against the front window's active tab.
    static func url(_ args: Arguments) async throws -> CheckOutcome {
        let name = try args.string("browser")
        guard let browser = Browser(rawValue: name) ?? Browser(bundleID: name) else { throw HostError.invalidArguments("browser is safari or chrome") }
        let windows = try await BrowserTabs(instance: try args.optionalInt("pid").map { Int32($0) }).windows(browser)
        guard let window = windows.first, let active = window.tabs.first(where: \.active) ?? window.tabs.first else {
            return CheckOutcome(passed: false, observed: ["windows": .number(Double(windows.count))], message: "\(browser.name) shows no tab")
        }
        let url = active.url ?? ""
        return CheckOutcome(passed: try compare(url, args), observed: ["url": .string(url), "title": active.title.map(JSONValue.string) ?? .null],
                            channel: ChannelUse(.scripting, "apple_event"))
    }

    /// `equals`, `contains` or `regex` (one of them), with optional `case_insensitive`.
    static func compare(_ text: String, _ args: Arguments) throws -> Bool {
        let equals = try args.optionalString("equals"), contains = try args.optionalString("contains"), regex = try args.optionalString("regex")
        guard [equals, contains, regex].compactMap({ $0 }).count == 1 else { throw HostError.invalidArguments("Give one of equals, contains and regex") }
        let options: String.CompareOptions = try args.bool("case_insensitive") ? [.caseInsensitive] : []
        if let equals { return text.compare(equals, options: options) == .orderedSame }
        if let contains { return text.range(of: contains, options: options) != nil }
        return text.range(of: regex!, options: options.union(.regularExpression)) != nil
    }

    static func numericallyEqual(_ a: JSONValue, _ b: JSONValue) -> Bool {
        guard let x = a.doubleValue, let y = b.doubleValue else { return false }
        return x == y
    }
}
