import AppKit
import Foundation
import HostKit
import MacData
import MacScripting
import MacSystem

/// Tier 1: apps' own scripting. Commands from an app's scripting dictionary sent as typed Apple Events (no script
/// text), AppleScript and JavaScript for Automation, Shortcuts, and browser tabs. Every run goes through the host's
/// policy as the `script` class, so an administrator can turn the whole tier off. By default scripts may not run
/// shell commands, show dialogs, or make macOS ask for consent.
enum ScriptingOperations {
    static func register(on host: ActionHost) {
        registerDictionaries(host.operations)
        registerScripts(host.operations)
        registerBrowsers(host.operations)
        registerShortcuts(host.operations)
    }

    static let appProperties: [String: JSONValue] = [
        "pid": ["type": "integer", "description": "The app's process; the surest way to address one instance."],
        "bundle_id": ["type": "string"],
        "app": ["type": "string", "description": "The app's name or bundle id, when it is running."],
    ]

    static func merged(_ a: [String: JSONValue], _ b: [String: JSONValue]) -> [String: JSONValue] { a.merging(b) { x, _ in x } }

    /// The installed app a request names, for reading its dictionary or profile (it need not be running).
    static func appURL(_ args: Arguments) throws -> URL {
        if let pid = try args.optionalInt("pid") {
            guard let url = RunningApps.app(Int32(pid))?.bundleURL else { throw HostError(.appNotRunning, "No running app has pid \(pid)") }
            return url
        }
        if let id = try args.optionalString("bundle_id") {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { throw HostError(.notFound, "No app has bundle id \(id)") }
            return url
        }
        if let name = try args.optionalString("app") {
            guard let url = RunningApps.installedURL(name) else { throw HostError(.notFound, "No app named \(name) is installed") }
            return url
        }
        throw HostError.invalidArguments("Give pid, bundle_id or app")
    }

    static func policyTarget(_ target: AETarget) -> PolicyTarget {
        let pid = target.runningPID
        return PolicyTarget(bundleID: target.bundleID, pid: pid, name: pid.flatMap { RunningApps.info($0)?.name })
    }

    static func policyTarget(_ url: URL) -> PolicyTarget {
        PolicyTarget(bundleID: Bundle(url: url)?.bundleIdentifier, name: url.deletingPathExtension().lastPathComponent)
    }

    static func timeout(_ args: Arguments, default fallback: Double = 30) throws -> TimeInterval {
        let timeout = try args.optionalDouble("timeout_s") ?? fallback
        guard timeout > 0, timeout <= AppleEventRunner.maxTimeout else {
            throw HostError.invalidArguments("timeout_s must be between 0 and \(Int(AppleEventRunner.maxTimeout))")
        }
        return timeout
    }

    // MARK: Dictionaries and profiles

    static func registerDictionaries(_ registry: OperationRegistry) {
        registry.register(OperationSpec(
            name: "app_profile", title: "What an app offers besides its window",
            description: "Read from an app's bundle, without running it: its scripting dictionary (suites, commands, key classes), App Intents, Siri intents, URL schemes and document types, and the semantic channels they give in order of preference.",
            inputSchema: DriverOperations.schema(appProperties),
            opClass: .observe, group: .scripting, readOnly: true, idempotent: true
        )) { args, context in
            let url = try appURL(args)
            try await context.authorize(PolicyRequest(op: "app_profile", opClass: .observe, args: args.values, target: policyTarget(url)))
            let profile = try await Blocking.run { try AppCapabilities.profile(appURL: url) }
            return OperationResult(profile.json, channel: ChannelUse(.scripting, "bundle"))
        }

        registry.register(OperationSpec(
            name: "script_commands", title: "An app's scripting commands",
            description: "The commands in an app's scripting dictionary, each with an input schema, whether it only reads, and the risks it carries. Run one with script_call. query keeps commands whose name or description contains it.",
            inputSchema: DriverOperations.schema(merged(appProperties, ["query": ["type": "string"], "include_hidden": ["type": "boolean"]])),
            opClass: .observe, group: .scripting, readOnly: true, idempotent: true
        )) { args, context in
            let url = try appURL(args)
            try await context.authorize(PolicyRequest(op: "script_commands", opClass: .observe, args: args.values, target: policyTarget(url)))
            let includeHidden = try args.bool("include_hidden")
            let query = try args.optionalString("query")?.lowercased()
            let tools = try await Blocking.run {
                ScriptingTools.tools(for: try DictionaryLoader.load(appURL: url), prefix: nil, includeHidden: includeHidden)
            }
            let shown = tools.filter { tool in query.map { tool.name.lowercased().contains($0) || tool.description.lowercased().contains($0) } ?? true }
            return OperationResult(["app": .string(url.deletingPathExtension().lastPathComponent), "commands": .array(shown.map { tool in
                ["name": .string(tool.name), "description": .string(tool.description), "input_schema": tool.inputSchema,
                 "read_only": .bool(tool.readOnly), "risks": .array(tool.risks.map { .string($0.rawValue) }), "suite": .string(tool.suite)]
            })], channel: ChannelUse(.scripting, "sdef"))
        }

        registry.register(OperationSpec(
            name: "script_call", title: "Run an app's scripting command",
            description: "Run one command from the app's scripting dictionary (see script_commands) as a typed Apple Event to that running app: no script text. arguments follow the command's input schema; objects are addressed as {\"path\": [{\"class\": \"document\", \"index\": 1}]}.",
            inputSchema: DriverOperations.schema(merged(appProperties, [
                "command": ["type": "string", "description": "The command's name from script_commands, such as make or get."],
                "arguments": ["type": "object"],
                "timeout_s": ["type": "number", "minimum": 0, "maximum": 600],
            ]), required: ["command"]),
            opClass: .script, group: .scripting, destructive: true
        )) { args, context in
            let target = try AETarget(arguments: args)
            guard let pid = target.runningPID, let url = RunningApps.app(pid)?.bundleURL else {
                throw HostError(.appNotRunning, "\(target) is not running; start it with app_open first")
            }
            let name = try args.string("command")
            let dictionary = try await Blocking.run { try DictionaryLoader.load(appURL: url) }
            guard let tool = ScriptingTools.tools(for: dictionary, prefix: nil, includeHidden: true)
                .first(where: { $0.name == name || $0.command.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw HostError(.notFound, "\(url.deletingPathExtension().lastPathComponent) has no scripting command \(name); see script_commands")
            }
            try await context.authorize(PolicyRequest(op: "script_call", opClass: .script, args: args.values, target: policyTarget(.pid(pid)),
                                                      risks: Set(tool.risks).union(RiskCategory.of(label: tool.command))))
            let result = try await AppleEventRunner(ledger: context.ledger)
                .call(tool, arguments: args["arguments"]?.objectValue ?? [:], dictionary: dictionary, target: .pid(pid), timeout: try timeout(args))
            return OperationResult(result.json, channel: result.channel)
        }
    }

    // MARK: Scripts

    static func registerScripts(_ registry: OperationRegistry) {
        registry.register(OperationSpec(
            name: "run_script", title: "Run AppleScript or JavaScript",
            description: "Run AppleScript (default) or JavaScript for Automation and return its result as JSON. With pid, bundle_id or app, every event the script sends to that app's kind goes to that one running instance. The script may not run shell commands, show dialogs, or make macOS ask for consent; an app that would ask fails with consent_required.",
            inputSchema: DriverOperations.schema(merged(appProperties, [
                "source": ["type": "string"],
                "language": ["type": "string", "enum": ["applescript", "javascript"]],
                "timeout_s": ["type": "number", "minimum": 0, "maximum": 600],
            ]), required: ["source"]),
            opClass: .script, group: .scripting, destructive: true, openWorld: true
        )) { args, context in
            let source = try args.string("source")
            let languageName = try args.optionalString("language") ?? "applescript"
            guard let language = ScriptLanguage(rawValue: languageName) else { throw HostError.invalidArguments("language is applescript or javascript") }
            let addressed = try ["pid", "bundle_id", "app"].contains { args[$0] != nil } ? AETarget(arguments: args) : nil
            try await context.authorize(PolicyRequest(op: "run_script", opClass: .script, args: args.values, target: addressed.map(policyTarget),
                                                      risks: RiskCategory.of(label: source)))
            let result = try await AppleEventRunner(ledger: context.ledger).run(source, language: language, target: addressed, timeout: try timeout(args))
            return OperationResult(result.json, channel: result.channel)
        }
    }

    // MARK: Browsers

    static func browser(_ args: Arguments) throws -> Browser {
        let name = try args.string("browser")
        guard let browser = Browser(rawValue: name) ?? Browser(bundleID: name) else {
            throw HostError.invalidArguments("browser is \(Browser.allCases.map(\.rawValue).joined(separator: " or "))")
        }
        return browser
    }

    static func registerBrowsers(_ registry: OperationRegistry) {
        let browserNames = JSONValue.array(Browser.allCases.map { .string($0.rawValue) })
        let address: [String: JSONValue] = [
            "window_id": ["type": "integer"], "window_index": ["type": "integer", "minimum": 1],
            "tab_index": ["type": "integer", "minimum": 1], "tab_id": ["type": "string"],
        ]
        let instance: [String: JSONValue] = ["pid": ["type": "integer", "description": "One running instance of the browser."]]

        registry.register(OperationSpec(
            name: "browser_tabs", title: "A browser's windows and tabs",
            description: "Every window of Safari or Chrome with its tabs: index, URL, title, id, and which is active.",
            inputSchema: DriverOperations.schema(merged(["browser": ["type": "string", "enum": browserNames]], instance), required: ["browser"]),
            opClass: .script, group: .scripting, readOnly: true
        )) { args, context in
            let browser = try browser(args), pid = try args.optionalInt("pid").map { Int32($0) }
            try await context.authorize(PolicyRequest(op: "browser_tabs", opClass: .script, args: args.values,
                                                      target: PolicyTarget(bundleID: browser.bundleID, pid: pid, name: browser.name)))
            let windows = try await BrowserTabs(instance: pid).windows(browser)
            return OperationResult(["windows": try JSONValue.encode(windows)], channel: ChannelUse(.scripting, "apple_event"))
        }

        registry.register(OperationSpec(
            name: "browser_open_tab", title: "Open a browser tab",
            description: "Open an http or https URL in a new tab of Safari or Chrome without bringing the browser forward or changing the tab the user is on. Cleanup closes it unless keep is true.",
            inputSchema: DriverOperations.schema(merged(merged([
                "browser": ["type": "string", "enum": browserNames], "url": ["type": "string"], "keep": ["type": "boolean"],
            ], instance), ["window_id": ["type": "integer"], "window_index": ["type": "integer", "minimum": 1]]), required: ["browser", "url"]),
            opClass: .script, group: .scripting, openWorld: true
        )) { args, context in
            let browser = try browser(args), pid = try args.optionalInt("pid").map { Int32($0) }
            guard let url = URL(string: try args.string("url")) else { throw HostError.invalidArguments("url is not a URL") }
            try await context.authorize(PolicyRequest(op: "browser_open_tab", opClass: .script, args: args.values,
                                                      target: PolicyTarget(bundleID: browser.bundleID, pid: pid, name: browser.name)))
            let window = try TabAddress(arguments: args.values).window
            let opened = try await BrowserTabs(ledger: context.ledger, instance: pid).open(url, in: browser, window: window, keep: try args.bool("keep"))
            return OperationResult(try JSONValue.encode(opened), channel: ChannelUse(.scripting, "apple_event"))
        }

        registry.register(OperationSpec(
            name: "browser_close_tab", title: "Close a browser tab",
            description: "Close a tab of Safari or Chrome: by window_id or window_index, and tab_index or tab_id; the front window's active tab by default. A 'close' risk.",
            inputSchema: DriverOperations.schema(merged(merged(["browser": ["type": "string", "enum": browserNames]], instance), address),
                                                 required: ["browser"]),
            opClass: .script, group: .scripting, destructive: true
        )) { args, context in
            let browser = try browser(args), pid = try args.optionalInt("pid").map { Int32($0) }
            try await context.authorize(PolicyRequest(op: "browser_close_tab", opClass: .script, args: args.values,
                                                      target: PolicyTarget(bundleID: browser.bundleID, pid: pid, name: browser.name), risks: [.close]))
            try await BrowserTabs(ledger: context.ledger, instance: pid).close(try TabAddress(arguments: args.values), in: browser)
            return OperationResult(["closed": true], channel: ChannelUse(.scripting, "apple_event"))
        }

        registry.register(OperationSpec(
            name: "safari_js", title: "Run JavaScript in a Safari tab",
            description: "Run JavaScript in a Safari tab (the front window's active tab by default) and return its result. Needs Safari's Develop setting \"Allow JavaScript from Apple Events\".",
            inputSchema: DriverOperations.schema(merged(["source": ["type": "string"], "timeout_s": ["type": "number", "minimum": 0, "maximum": 600]], address),
                                                 required: ["source"]),
            opClass: .script, group: .scripting, destructive: true, openWorld: true
        )) { args, context in
            let source = try args.string("source")
            try await context.authorize(PolicyRequest(op: "safari_js", opClass: .script, args: args.values,
                                                      target: PolicyTarget(bundleID: Browser.safari.bundleID, name: "Safari"),
                                                      risks: RiskCategory.of(label: source)))
            let result = try await SafariJS(runner: AppleEventRunner(ledger: context.ledger))
                .run(source, in: try TabAddress(arguments: args.values), timeout: try timeout(args))
            return OperationResult(result.json, channel: result.channel)
        }
    }

    // MARK: Shortcuts

    static func registerShortcuts(_ registry: OperationRegistry) {
        registry.register(OperationSpec(
            name: "shortcuts_list", title: "The user's shortcuts",
            description: "Every shortcut in the user's Shortcuts library, with its identifier and folder.",
            inputSchema: DriverOperations.schema([:]), opClass: .script, group: .scripting, readOnly: true, idempotent: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "shortcuts_list", opClass: .script, args: args.values))
            return OperationResult(["shortcuts": try JSONValue.encode(try await Shortcuts().list())], channel: ChannelUse(.scripting, "shortcuts"))
        }

        registry.register(OperationSpec(
            name: "shortcuts_run", title: "Run a shortcut",
            description: "Run one of the user's shortcuts by name, with text, JSON or files as input, and return its output. What a shortcut does is up to it: the host cannot undo it.",
            inputSchema: DriverOperations.schema([
                "name": ["type": "string"], "input": ["type": "string"], "input_json": ["type": "object"],
                "input_files": ["type": "array", "items": ["type": "string"]],
                "output_type": ["type": "string", "description": "A type identifier for the output, such as public.plain-text."],
                "timeout_s": ["type": "number", "minimum": 0, "maximum": 600],
            ], required: ["name"]),
            opClass: .script, group: .scripting, destructive: true, openWorld: true
        )) { args, context in
            let name = try args.string("name")
            let files = try args.strings("input_files")
            try await context.authorize(PolicyRequest(op: "shortcuts_run", opClass: .script, args: args.values, paths: files,
                                                      risks: RiskCategory.of(label: name)))
            let input: ShortcutInput?
            if let text = try args.optionalString("input") { input = .text(text) }
            else if let json = args["input_json"] { input = .json(json) }
            else if !files.isEmpty { input = .files(files.map { URL(fileURLWithPath: HostPaths.expand($0)) }) }
            else { input = nil }
            let result = try await Shortcuts(ledger: context.ledger).run(name: name, input: input, outputType: try args.optionalString("output_type"),
                                                                         timeout: try timeout(args, default: 60))
            return OperationResult(result.json, channel: result.channel)
        }
    }

    // MARK: Undo

    /// Tabs the host opened, by `browser_open_tab` (`closeTab`) or `open_url` (`close_url`), closed by cleanup.
    static func registerUndo(_ registry: UndoRegistry) {
        registry.register(.closeTab) { undo, _ in
            guard case .closeTab(_, let identifier) = undo else { return }
            do {
                try await BrowserTabs().close(identifier: identifier)
            } catch let error as HostError where error.code == .notFound && alreadyGone(error) {
                return
            }
        }

        registry.register(.custom(URLOpener.closeURLUndo)) { undo, _ in
            guard case .custom(_, let arguments) = undo, let url = arguments["url"]?.stringValue else { return }
            let bundleID = arguments["bundle_id"]?.stringValue
            guard let browser = bundleID.flatMap(Browser.init(bundleID:)) else {
                throw HostError(.unsupportedAction, "\(bundleID ?? "The app") opened \(url) in a way the host cannot close by itself")
            }
            let pid = arguments["pid"]?.intValue.map { Int32($0) }
            if let pid, RunningApps.app(pid) == nil { return }  // The browser has quit.
            let windows = try await BrowserTabs(instance: pid).windows(browser)
            let wanted = comparable(url)
            let matches = windows.flatMap { window in window.tabs.filter { comparable($0.url ?? "") == wanted }.map { (window, $0) } }
            guard !matches.isEmpty else { return }  // Already closed.
            guard matches.count == 1, let (window, tab) = matches.first else {
                throw HostError(.commandFailed, "\(matches.count) tabs show \(url); leaving them all open rather than closing one of the user's")
            }
            var identifier: [String: JSONValue] = ["browser": .string(browser.rawValue), "window_id": .number(Double(window.id)),
                                                   "index": .number(Double(tab.index)), "url": .string(tab.url ?? url)]
            if let id = tab.id { identifier["tab_id"] = .string(id) }
            if let pid { identifier["pid"] = .number(Double(pid)) }
            try await BrowserTabs().close(identifier: JSONValue.object(identifier).jsonString())
        }
    }

    /// A tab, window or browser that is already gone needs nothing closed; a tab that now shows another page is
    /// left open and reported.
    static func alreadyGone(_ error: HostError) -> Bool {
        ["already be closed", "has quit", "is gone"].contains { error.message.contains($0) }
    }

    /// Pages compare without scheme, fragment or trailing slash, as MacScripting matches them.
    static func comparable(_ url: String) -> String {
        var text = url.split(separator: "#", maxSplits: 1).first.map(String.init) ?? url
        if let range = text.range(of: "://") { text = String(text[range.upperBound...]) }
        while text.hasSuffix("/") { text.removeLast() }
        return text.lowercased()
    }
}
