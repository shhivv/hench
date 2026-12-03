import Foundation
import HostKit
import MacAX
import MacDisplay
import MacInput
import MacSystem

/// arc-cua's sixteen driver tools, with its names, input schemas, results and error codes, so anything written
/// against arc-cua's MCP server (its benchmark harness included) drives the host unchanged. Every call also passes
/// the host's policy, and its changes go to the caller's ledger.
enum DriverOperations {
    static let settleProperty: JSONValue = [
        "type": "boolean",
        "description": "After acting, wait until the app has finished reacting (up to 2 s) and return a fresh snapshot of the window, with settled: reacted, timed_out, elapsed_ms.",
    ]
    static let rawCommon: [String: JSONValue] = [
        "window_id": ["type": "integer", "description": "The window; defaults to the snapshot's window, else the app's focused window."],
        "snapshot": ["type": "string", "description": "Send the input to this snapshot's window, and refuse it if the app changed since."],
    ]
    static var inputCommon: [String: JSONValue] { rawCommon.merging(["settle": settleProperty]) { a, _ in a } }
    static let point: JSONValue = ["type": "number"]

    static func schema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "object", "properties": .object(properties), "additionalProperties": false]
        if !required.isEmpty { schema["required"] = .array(required.map(JSONValue.string)) }
        return .object(schema)
    }

    static func register(on host: ActionHost) {
        let driver = host.driver
        let registry = host.operations
        registerReading(registry, driver)
        registerActing(registry, driver)
        registerInput(registry, driver)
    }

    // MARK: Rendering, as arc-cua's server renders

    static func render(_ snapshot: Snapshot, _ driver: DesktopDriver, query: String? = nil) -> [String: JSONValue] {
        var elements = snapshot.elements.filter(\.visible)
        if let query, !query.isEmpty {
            let needle = query.lowercased()
            elements = elements.filter { element in
                [element.role, element.name, element.value.map(text) ?? ""].contains { $0.lowercased().contains(needle) }
            }
        }
        var result: [String: JSONValue] = [
            "snapshot": .string(driver.snapshots.keep(snapshot)),
            "pid": .number(Double(snapshot.pid)),
            "window_id": snapshot.windowID.map { .number(Double($0)) } ?? .null,
            "application": .string(snapshot.application),
            "window": .string(snapshot.window),
            "elements": .array(elements.map(\.compact)),
        ]
        if let hint = snapshot.context["hint"] { result["hint"] = hint }
        return result
    }

    static func text(_ value: JSONValue) -> String {
        if let string = value.stringValue { return string }
        return value.jsonString()
    }

    static func settled(_ report: SettleReport) -> JSONValue {
        var settled: [String: JSONValue] = ["reacted": .bool(report.reacted), "timed_out": .bool(report.timedOut),
                                            "elapsed_ms": .number((report.elapsedMs * 10).rounded() / 10)]
        if report.cancelled { settled["cancelled"] = true }
        return .object(settled)
    }

    static func result(_ outcome: DesktopDriver.Outcome, _ driver: DesktopDriver) -> OperationResult {
        var response: [String: JSONValue] = ["status": .string(outcome.status), "elapsed_ms": .number((outcome.elapsedMs * 10).rounded() / 10)]
        if !outcome.changes.isEmpty { response["changes"] = .array(outcome.changes.map(JSONValue.string)) }
        if let fresh = outcome.fresh { response["fresh"] = .object(render(fresh, driver)) }
        if let report = outcome.settled { response["settled"] = settled(report) }
        if outcome.parked { response["parked"] = true }
        if let channel = outcome.channel { response["channel"] = ["tier": .number(Double(channel.tier.rawValue)), "mechanism": .string(channel.mechanism)] }
        return OperationResult(.object(response), channel: outcome.channel, status: outcome.status,
                               summary: ["status": .string(outcome.status), "changes": .array(outcome.changes.map(JSONValue.string))])
    }

    static func screenshotResult(_ shot: MacDisplay.Screenshot) -> (JSONValue, Data) {
        (["width": .number(Double(shot.width)), "height": .number(Double(shot.height)),
          "scale": .number((shot.scale * 10000).rounded() / 10000), "window_id": .number(Double(shot.windowID)), "title": .string(shot.title)],
         shot.png)
    }

    // MARK: Policy

    static func target(_ pid: Int32, window: UInt32? = nil) throws -> PolicyTarget {
        guard let app = RunningApps.info(pid) else { throw HostError(.appNotRunning, "No running app has pid \(pid)") }
        return PolicyTarget(bundleID: app.bundleID, pid: pid, name: app.name, windowID: window)
    }

    static func authorize(
        _ context: OperationContext, _ op: String, _ opClass: OpClass, _ args: Arguments, pid: Int32?, window: UInt32? = nil,
        label: String? = nil, chord: KeyChord? = nil
    ) async throws {
        try await context.authorize(request(op, opClass, args, target: try pid.map { try target($0, window: window) }, label: label, chord: chord))
    }

    /// What policy judges: the label of the element the action triggers, and the chord it presses (⌘⏎ sends).
    static func request(_ op: String, _ opClass: OpClass, _ args: Arguments, target: PolicyTarget?, label: String?, chord: KeyChord?) -> PolicyRequest {
        PolicyRequest(op: op, opClass: opClass, args: args.values, target: target, chord: chord, risks: label.map(RiskCategory.of(label:)) ?? [])
    }

    /// Roles whose click changes a setting or a value, never commits anything, whatever the label says: ticking
    /// "Subscribe" or "Send me updates" neither buys nor sends. Any other role, unknown ones too, keeps its label's risk.
    static let inertRoles: Set<String> = [
        "checkbox", "radiobutton", "switch", "toggle", "textfield", "textarea", "securetextfield", "searchfield", "combobox",
        "popupbutton", "slider", "incrementor", "stepper", "tab", "radiogroup", "statictext", "row", "cell", "image", "group",
        "disclosuretriangle", "scrollarea", "list", "table", "outline", "colorwell", "datefield", "levelindicator",
    ]

    /// The label whose risk an action carries: the element's, when the action presses it (a click), and the element
    /// is something a press commits (a button, link or menu item), not a box, field or choice.
    static func triggeredLabel(_ element: Element?, _ kind: ActionKind) -> String? {
        guard let element, kind == .click || kind == .doubleClick else { return nil }
        let role = element.role.lowercased()
        let bare = role.hasPrefix("ax") ? String(role.dropFirst(2)) : role
        return inertRoles.contains(bare) ? nil : element.name
    }

    /// The label of the control a left click at a global point presses, read by hit-testing the app, so a click by
    /// coordinates is judged by what it presses, as an act click is. Text and images inside a button stand for the
    /// button; fields, checkboxes and other inert controls carry no label.
    static func labelUnder(_ point: Point, pid: Int32) -> String? {
        let app = AXElement.application(pid)
        app.setMessagingTimeout(0.5)
        var chain: [(role: String, label: String?)] = []
        var element = app.element(at: point)
        while let current = element, chain.count < 5 {
            let label = [current.title, current.string("AXDescription")].compactMap { $0 }.first { !$0.isEmpty }
            chain.append((current.role ?? "", label))
            element = current.parent
        }
        return pressedLabel(chain)
    }

    /// Roles a click presses.
    static let pressableRoles: Set<String> = ["button", "link", "menuitem", "menubaritem", "menubutton", "splitbutton"]
    /// Roles that hold controls: a click that reaches one pressed nothing in particular.
    static let containerRoles: Set<String> = ["window", "sheet", "dialog", "webarea", "application", "toolbar", "splitgroup", "browser"]

    /// From the element hit up through its ancestors: the label of the first pressable one. Inert elements (text, images,
    /// groups) defer to their parent; an unknown role with a label counts, since it may press something.
    static func pressedLabel(_ chain: [(role: String, label: String?)]) -> String? {
        for (role, label) in chain {
            let lowered = role.lowercased()
            let bare = lowered.hasPrefix("ax") ? String(lowered.dropFirst(2)) : lowered
            if pressableRoles.contains(bare) { return label }
            if containerRoles.contains(bare) { return nil }
            if inertRoles.contains(bare) || bare.isEmpty { continue }
            if let label { return label }
        }
        return nil
    }

    static func pid(_ args: Arguments) throws -> Int32 { Int32(try args.int("pid")) }
    static func window(_ args: Arguments) throws -> UInt32? { try args.optionalInt("window_id").map { UInt32($0) } }

    static func input(_ context: OperationContext) -> InputDelivering {
        ParkingInput(base: BackgroundInput(ledger: context.ledger), parking: .shared, ledger: context.ledger)
    }

    // MARK: Reading

    static func registerReading(_ registry: OperationRegistry, _ driver: DesktopDriver) {
        registry.register(OperationSpec(
            name: "status", title: "What the host can do",
            description: "What the host can do on this Mac: its version, the macOS version, whether Accessibility and Screen Recording are granted to it, whether background input works, and whether minimized windows and hidden apps can take input events (virtual_display).",
            inputSchema: schema([:]), opClass: .observe, group: .driver, readOnly: true, idempotent: true
        )) { _, _ in
            let permissions = PermissionsReport.current()
            let input = InputCapabilities.current()
            return OperationResult([
                "version": .string(HostVersion.current),
                "macos": .string(ProcessInfo.processInfo.operatingSystemVersionString),
                "permissions": ["accessibility": .bool(permissions.accessibility), "screen_recording": .bool(permissions.screenRecording)],
                "background_input": .bool(input.processInput),
                "virtual_display": .bool(VirtualDisplay.isAvailable),
            ])
        }

        registry.register(OperationSpec(
            name: "apps", title: "Running apps",
            description: "Running apps with a user interface: pid, name, bundle_id, frontmost, hidden.",
            inputSchema: schema([:]), opClass: .observe, group: .driver, readOnly: true, idempotent: true
        )) { args, context in
            try await authorize(context, "apps", .observe, args, pid: nil)
            let apps = RunningApps.list().map { app -> JSONValue in
                ["pid": .number(Double(app.pid)), "name": .string(app.name), "bundle_id": .string(app.bundleID ?? ""),
                 "frontmost": .bool(app.frontmost), "hidden": .bool(app.hidden)]
            }
            return OperationResult(["apps": .array(apps)])
        }

        registry.register(OperationSpec(
            name: "windows", title: "An app's windows",
            description: "All of an app's windows: those on screen front to back, then minimized ones and a hidden app's. Each has a window_id that observe and the input tools accept.",
            inputSchema: schema(["pid": ["type": "integer"]], required: ["pid"]), opClass: .observe, group: .driver, readOnly: true, idempotent: true,
            needsScreen: true
        )) { args, context in
            let pid = try pid(args)
            try await authorize(context, "windows", .observe, args, pid: pid)
            let windows = try await Blocking.run { try driver.windows(pid: pid) }
            return OperationResult(["windows": .array(windows.map { window -> JSONValue in
                var entry: [String: JSONValue] = ["window_id": .number(Double(window.windowID)), "title": .string(window.title),
                                                  "on_screen": .bool(window.onScreen)]
                if window.minimized { entry["minimized"] = true }
                if window.parked { entry["parked"] = true }
                if let bounds = window.bounds {
                    entry["bounds"] = ["x": .number(bounds.x), "y": .number(bounds.y), "width": .number(bounds.width), "height": .number(bounds.height)]
                }
                return .object(entry)
            })])
        }

        registry.register(OperationSpec(
            name: "observe", title: "Read a window",
            description: "Read one window as elements: id, role, name, value and the actions each offers. Without window_id, the app's focused window (or its minimized window, or a hidden app's window). Only what is on screen in the window is read. The result names its window_id; actions on the snapshot go to it. Returns a snapshot id for act. query keeps elements whose role, name or value contains it. Elements have no coordinates; use screenshot and click_at for what they do not cover.",
            inputSchema: schema([
                "pid": ["type": "integer"],
                "window_id": ["type": "integer", "description": "The exact window; from windows or a snapshot."],
                "query": ["type": "string"],
                "screenshot": ["type": "boolean", "description": "Also return a PNG of the window."],
            ], required: ["pid"]),
            opClass: .observe, group: .driver, readOnly: true, needsScreen: true
        )) { args, context in
            let pid = try pid(args), window = try window(args)
            try await authorize(context, "observe", .observe, args, pid: pid, window: window)
            let snapshot = try await Blocking.run { try driver.observe(pid: pid, windowID: window) }
            var result = render(snapshot, driver, query: try args.optionalString("query"))
            var images: [Data] = []
            if try args.bool("screenshot") {
                let (summary, png) = screenshotResult(try await driver.screenshot(pid: pid, windowID: snapshot.windowID, snapshot: nil,
                                                                                  ledger: context.ledger))
                result["screenshot"] = summary
                images.append(png)
            }
            return OperationResult(.object(result), images: images, channel: ChannelUse(.accessibility, "ax.observe"),
                                   summary: ["snapshot": result["snapshot"] ?? .null, "window_id": result["window_id"] ?? .null,
                                             "elements": .number(Double(snapshot.elements.count))])
        }

        registry.register(OperationSpec(
            name: "settle", title: "Wait for an app to settle",
            description: "Wait until the snapshot's app has finished reacting, then return a fresh snapshot of its window with settled: reacted (whether the app reacted since the snapshot), timed_out, elapsed_ms. Use it when an app shows its result late, after an action that already settled. With no reaction it returns after reaction_s (default 0.6); after one, once quiet_s (default 0.15) pass without another; never after more than timeout_s (default 2).",
            inputSchema: schema([
                "snapshot": ["type": "string"],
                "reaction_s": ["type": "number", "minimum": 0, "maximum": 30],
                "quiet_s": ["type": "number", "minimum": 0, "maximum": 30],
                "timeout_s": ["type": "number", "minimum": 0, "maximum": 30],
            ], required: ["snapshot"]),
            opClass: .observe, group: .driver, readOnly: true, needsScreen: true
        )) { args, context in
            let snapshot = try driver.snapshots.snapshot(try args.string("snapshot"))
            try await authorize(context, "settle", .observe, args, pid: snapshot.pid, window: snapshot.windowID)
            let reaction = try args.optionalDouble("reaction_s") ?? 0.6, quiet = try args.optionalDouble("quiet_s") ?? 0.15
            let timeout = try args.optionalDouble("timeout_s") ?? 2
            let (fresh, report) = try await Blocking.run {
                try driver.settle(snapshot, reaction: reaction, quiet: quiet, timeout: timeout, isCancelled: { context.isCancelled })
            }
            var result = fresh.map { render($0, driver) } ?? ["window_gone": true]
            result["settled"] = settled(report)
            return OperationResult(.object(result))
        }

        registry.register(OperationSpec(
            name: "wait", title: "Wait for a window to change",
            description: "Wait until the app's structure changes after a snapshot (a sheet, window or menu comes or goes), or until timeout_s (default 1), then return a fresh snapshot. Use it after an action that should open something.",
            inputSchema: schema(["snapshot": ["type": "string"], "timeout_s": ["type": "number", "minimum": 0, "maximum": 30]], required: ["snapshot"]),
            opClass: .observe, group: .driver, readOnly: true, needsScreen: true
        )) { args, context in
            let snapshot = try driver.snapshots.snapshot(try args.string("snapshot"))
            try await authorize(context, "wait", .observe, args, pid: snapshot.pid, window: snapshot.windowID)
            let timeout = try args.optionalDouble("timeout_s") ?? 1
            let fresh = try await Blocking.run { try driver.wait(snapshot, timeout: timeout, isCancelled: { context.isCancelled }) }
            return OperationResult(.object(render(fresh, driver)))
        }

        registry.register(OperationSpec(
            name: "commands", title: "An app's menu commands",
            description: "The app's menu bar as commands: path, shortcut, and whether each is enabled or checked ('enabled' is as the app last updated it and can lag; run_command presses the item anyway). query keeps commands whose path contains it.",
            inputSchema: schema(["pid": ["type": "integer"], "query": ["type": "string"]], required: ["pid"]),
            opClass: .observe, group: .driver, readOnly: true, idempotent: true
        )) { args, context in
            let pid = try pid(args)
            try await authorize(context, "commands", .observe, args, pid: pid)
            let query = try args.optionalString("query")
            let commands = try await Blocking.run { try driver.commands(pid: pid, query: query) }
            return OperationResult(["commands": .array(commands.map(\.compact))], channel: ChannelUse(.accessibility, "ax.menus"))
        }

        registry.register(OperationSpec(
            name: "release", title: "Release an app",
            description: "Stop working with an app, or with every app when pid is left out, and put back any window moved out of sight to work in it (minimized or hidden again). Its snapshots expire.",
            inputSchema: schema(["pid": ["type": "integer"]]), opClass: .observe, group: .driver, idempotent: true
        )) { args, _ in
            let pid = try args.optionalInt("pid").map { Int32($0) }
            let released = try await Blocking.run { driver.release(pid: pid) }
            return OperationResult(["released": .array(released.map { .number(Double($0)) })])
        }
    }

    // MARK: Acting on elements and menus

    static func registerActing(_ registry: OperationRegistry, _ driver: DesktopDriver) {
        let actions = ActionKind.allCases.map(\.rawValue)
        registry.register(OperationSpec(
            name: "act", title: "Act on an element",
            description: "Perform one action on an element of a snapshot. Actions: " + actions.joined(separator: ", ") + ". SET_VALUE and TYPE_TEXT take value; PRESS_KEY takes key (ENTER, TAB, ESCAPE, ARROW_DOWN...); HOTKEY takes hotkey (MOD+S; MOD is Command); SCROLL takes direction (UP, DOWN, LEFT, RIGHT); CLICK may take modifier (MOD or SHIFT); DRAG_TO takes to (the element to drop on) and DRAG_BY dx and dy. Returns status 'done', or 'changed'/'stale' with a fresh snapshot when the app changed since the snapshot, in which case nothing was done.",
            inputSchema: schema([
                "snapshot": ["type": "string"],
                "action": ["type": "string", "enum": .array(actions.map(JSONValue.string))],
                "element": ["type": "string"],
                "value": ["type": ["string", "number", "boolean"]],
                "key": ["type": "string"],
                "hotkey": ["type": "string"],
                "direction": ["type": "string", "enum": ["UP", "DOWN", "LEFT", "RIGHT"]],
                "modifier": ["type": "string", "enum": ["MOD", "SHIFT"]],
                "to": ["type": "string", "description": "DRAG_TO: the element to drop on."],
                "dx": ["type": "number"], "dy": ["type": "number"],
                "settle": settleProperty,
            ], required: ["snapshot", "action"]),
            opClass: .act, group: .driver, destructive: true, needsScreen: true
        )) { args, context in
            let snapshot = try driver.snapshots.snapshot(try args.string("snapshot"))
            guard let kind = ActionKind(rawValue: try args.string("action")) else {
                throw HostError.invalidArguments("Unknown action \(try args.string("action")); use one of \(actions.joined(separator: ", "))")
            }
            let element = try args.optionalString("element")
            let label = triggeredLabel(element.flatMap { id in snapshot.elements.first { $0.id == id } }, kind)
            let chord = try (args.optionalString("hotkey") ?? args.optionalString("key")).map { try KeyChord(parsing: $0) }
            try await authorize(context, "act", .act, args, pid: snapshot.pid, window: snapshot.windowID, label: label, chord: chord)
            let modifiers = try args.optionalString("modifier").map { try KeyModifiers(names: [$0]) } ?? []
            let drag = DesktopDriver.Drag(to: try args.optionalString("to"), dx: try args.optionalDouble("dx"), dy: try args.optionalDouble("dy"))
            let value = args["value"], direction = try args.optionalString("direction"), settle = try args.bool("settle")
            let input = input(context)
            let outcome = try await Blocking.run {
                try driver.act(snapshot, kind, element: element, value: value, key: chord, direction: direction, modifiers: modifiers,
                               drag: drag, settle: settle, input: input, isCancelled: { context.isCancelled })
            }
            return result(outcome, driver)
        }

        registry.register(OperationSpec(
            name: "run_command", title: "Run a menu command",
            description: "Run a menu command by path, such as 'File > Export > PDF…', with the app in the background. Commands act on the app's key window: the given window (else the app's focused one) holds key focus while the command runs, without being raised.",
            inputSchema: schema([
                "pid": ["type": "integer"],
                "window_id": ["type": "integer", "description": "The window the command is for; defaults to the app's focused window."],
                "path": ["anyOf": [["type": "string"], ["type": "array", "items": ["type": "string"]]]],
                "settle": settleProperty,
            ], required: ["pid", "path"]),
            opClass: .act, group: .driver, destructive: true, needsScreen: true
        )) { args, context in
            let pid = try pid(args)
            guard let pathValue = args["path"] else { throw HostError.invalidArguments("path is required") }
            let path = try MenuPath.parse(pathValue)
            try await authorize(context, "run_command", .act, args, pid: pid, label: path.last)
            let settle = try args.bool("settle")
            let window = try window(args), input = input(context)
            let outcome = try await Blocking.run {
                try driver.runCommand(pid: pid, path: path, windowID: window, input: input, settle: settle, isCancelled: { context.isCancelled })
            }
            var result = result(outcome, driver)
            if case .object(var response) = result.structured {
                response["parked"] = nil  // arc-cua's run_command does not report parking.
                result.structured = .object(response)
            }
            return result
        }
    }

    // MARK: Pixels and raw input

    static func registerInput(_ registry: OperationRegistry, _ driver: DesktopDriver) {
        registry.register(OperationSpec(
            name: "screenshot", title: "Screenshot a window",
            description: "PNG of the app's window, for canvases and custom-drawn UI that observe does not cover. scale is image pixels per window point: divide pixel positions by it for click_at.",
            inputSchema: schema(["pid": ["type": "integer"]].merging(rawCommon) { a, _ in a }, required: ["pid"]),
            opClass: .observe, group: .driver, readOnly: true, needsScreen: true
        )) { args, context in
            let pid = try pid(args)
            let snapshot = try args.optionalString("snapshot").map(driver.snapshots.snapshot)
            try await authorize(context, "screenshot", .observe, args, pid: pid, window: try window(args) ?? snapshot?.windowID)
            let shot = try await driver.screenshot(pid: pid, windowID: try window(args), snapshot: snapshot, ledger: context.ledger)
            let (summary, png) = screenshotResult(shot)
            return OperationResult(["screenshot": summary], images: [png], channel: ChannelUse(.vision, "screencapturekit"))
        }

        registry.register(OperationSpec(
            name: "read_text", title: "Read a window's text with Vision",
            description: "The text in the app's window as Vision reads it from pixels, for what observe does not expose (canvases, images, custom-drawn UI). Each line has its text, confidence and bounds in points from the window's top-left corner, the coordinates click_at takes. find keeps lines containing it, whole-line matches first; fast trades accuracy for speed.",
            inputSchema: schema(["pid": ["type": "integer"], "find": ["type": "string"], "fast": ["type": "boolean"]].merging(rawCommon) { a, _ in a },
                                required: ["pid"]),
            opClass: .observe, group: .driver, readOnly: true, needsScreen: true
        )) { args, context in
            let pid = try pid(args)
            let snapshot = try args.optionalString("snapshot").map(driver.snapshots.snapshot)
            try await authorize(context, "read_text", .observe, args, pid: pid, window: try window(args) ?? snapshot?.windowID)
            let read = try await driver.readText(pid: pid, windowID: try window(args), snapshot: snapshot, fast: try args.bool("fast"),
                                                 ledger: context.ledger)
            var lines = read.lines
            if let find = try args.optionalString("find")?.lowercased(), !find.isEmpty {
                lines = lines.filter { $0.text.lowercased().contains(find) }
                    .sorted { ($0.text.lowercased() == find ? 1 : 0, $0.confidence) > ($1.text.lowercased() == find ? 1 : 0, $1.confidence) }
            }
            let origin = read.windowBounds
            return OperationResult([
                "window_id": .number(Double(read.windowID)),
                "lines": .array(lines.map { line in
                    ["text": .string(line.text), "confidence": .number((line.confidence * 100).rounded() / 100),
                     "x": .number(line.bounds.x - origin.x), "y": .number(line.bounds.y - origin.y),
                     "width": .number(line.bounds.width), "height": .number(line.bounds.height)]
                }),
                "elapsed_ms": .number((read.elapsedMs * 10).rounded() / 10),
            ], channel: ChannelUse(.vision, "vision.ocr"), summary: ["window_id": .number(Double(read.windowID)), "lines": .number(Double(lines.count))])
        }

        /// Shared by the raw input tools: authorize, then send through the driver to the right window.
        @Sendable func raw(
            _ op: String, _ args: Arguments, _ context: OperationContext, chord: KeyChord? = nil, clickAt: (x: Double, y: Double)? = nil,
            send: @escaping @Sendable (InputDelivering, InputTarget) throws -> ChannelUse
        ) async throws -> OperationResult {
            let pid = try pid(args), window = try window(args)
            let snapshot = try args.optionalString("snapshot").map(driver.snapshots.snapshot)
            let windowID = window ?? snapshot?.windowID
            var label: String?
            if let clickAt {
                let targetWindow = windowID ?? AXElement.application(pid).element("AXFocusedWindow")?.windowID
                if let bounds = targetWindow.flatMap(WindowServer.window)?.bounds {
                    label = labelUnder(Point(x: bounds.x + clickAt.x, y: bounds.y + clickAt.y), pid: pid)
                }
            }
            try await authorize(context, op, .rawInput, args, pid: pid, window: windowID, label: label, chord: chord)
            let settle = try args.bool("settle")
            let input = input(context), ledger = context.ledger
            let outcome = try await Blocking.run {
                try driver.input(pid: pid, windowID: window, snapshot: snapshot, settle: settle, ledger: ledger,
                                 isCancelled: { context.isCancelled }) { target in try send(input, target) }
            }
            return result(outcome, driver)
        }

        @Sendable func global(_ target: InputTarget, _ x: Double, _ y: Double) -> Point {
            Point(x: (target.windowBounds?.x ?? 0) + x, y: (target.windowBounds?.y ?? 0) + y)
        }

        registry.register(OperationSpec(
            name: "click_at", title: "Click at a point",
            description: "Click at x, y: points from the window's top-left corner. Prefer act on an element when one exists.",
            inputSchema: schema([
                "pid": ["type": "integer"], "x": point, "y": point,
                "button": ["type": "string", "enum": ["left", "right"]],
                "count": ["type": "integer", "minimum": 1, "maximum": 3],
                "modifiers": ["type": "array", "items": ["type": "string", "enum": ["MOD", "SHIFT", "ALT", "CTRL"]]],
            ].merging(inputCommon) { a, _ in a }, required: ["pid", "x", "y"]),
            opClass: .rawInput, group: .driver, destructive: true, needsScreen: true
        )) { args, context in
            let x = try args.double("x"), y = try args.double("y"), count = try args.optionalInt("count") ?? 1
            let buttonName = try args.optionalString("button") ?? "left"
            guard let button = MouseButton(rawValue: buttonName), button == .left || button == .right else {
                throw HostError.invalidArguments("Unsupported button '\(buttonName)'; use left or right")
            }
            guard (1...3).contains(count) else { throw HostError.invalidArguments("count must be 1, 2 or 3") }
            let modifiers = try KeyModifiers(names: try args.strings("modifiers"))
            // A right click opens a menu; only a left click presses what is under it.
            return try await raw("click_at", args, context, clickAt: button == .left ? (x, y) : nil) { input, target in
                try input.click(target, at: global(target, x, y), button: button, count: count, modifiers: modifiers)
            }
        }

        registry.register(OperationSpec(
            name: "drag", title: "Drag through points",
            description: "Press at the first point, move through the others and release at the last (sliders, canvases, drag and drop).",
            inputSchema: schema([
                "pid": ["type": "integer"],
                "points": ["type": "array", "minItems": 2, "items": ["type": "array", "items": point, "minItems": 2, "maxItems": 2]],
            ].merging(inputCommon) { a, _ in a }, required: ["pid", "points"]),
            opClass: .rawInput, group: .driver, destructive: true, needsScreen: true
        )) { args, context in
            let points = try (args["points"]?.arrayValue ?? []).map { item -> (Double, Double) in
                guard let pair = item.arrayValue, pair.count == 2, let x = pair[0].doubleValue, let y = pair[1].doubleValue else {
                    throw HostError.invalidArguments("Each point is [x, y]")
                }
                return (x, y)
            }
            guard points.count >= 2 else { throw HostError.invalidArguments("A drag needs at least two points") }
            return try await raw("drag", args, context) { input, target in
                try input.drag(target, along: points.map { global(target, $0.0, $0.1) }, modifiers: [])
            }
        }

        registry.register(OperationSpec(
            name: "scroll_at", title: "Scroll at a point",
            description: "Scroll the content under x, y by dx, dy points; positive dy shows what is above.",
            inputSchema: schema(["pid": ["type": "integer"], "x": point, "y": point, "dx": point, "dy": point].merging(inputCommon) { a, _ in a },
                                required: ["pid", "x", "y"]),
            opClass: .rawInput, group: .driver, destructive: true, needsScreen: true
        )) { args, context in
            let x = try args.double("x"), y = try args.double("y")
            let dx = (try args.optionalDouble("dx") ?? 0).rounded(), dy = (try args.optionalDouble("dy") ?? 0).rounded()
            return try await raw("scroll_at", args, context) { input, target in
                try input.scroll(target, at: global(target, x, y), dx: dx, dy: dy)
            }
        }

        registry.register(OperationSpec(
            name: "press", title: "Press a key",
            description: "Press a key (ENTER, TAB, ESCAPE, ARROW_DOWN...) or a chord (MOD+S; MOD is Command) in the app.",
            inputSchema: schema(["pid": ["type": "integer"], "keys": ["type": "string"]].merging(inputCommon) { a, _ in a }, required: ["pid", "keys"]),
            opClass: .rawInput, group: .driver, destructive: true, needsScreen: true
        )) { args, context in
            let chord = try KeyChord(parsing: try args.string("keys"))
            return try await raw("press", args, context, chord: chord) { input, target in try input.press(target, chord: chord) }
        }

        registry.register(OperationSpec(
            name: "type_text", title: "Type text",
            description: "Type text as key events where the app has key focus. To fill a field, prefer act with SET_VALUE.",
            inputSchema: schema(["pid": ["type": "integer"], "text": ["type": "string"]].merging(inputCommon) { a, _ in a }, required: ["pid", "text"]),
            opClass: .rawInput, group: .driver, destructive: true, needsScreen: true
        )) { args, context in
            let text = try args.string("text")
            return try await raw("type_text", args, context) { input, target in try input.type(target, text: text) }
        }
    }
}
