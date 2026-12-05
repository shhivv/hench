import Foundation
import HostKit
import AppKit
import CoreServices
import MacData
import MacScripting
import MacSystem

/// Tier 0: apps, URLs, files, the shell, defaults, the clipboard, calendars, reminders and contacts,
/// through their own APIs rather than through any app's interface.
enum DataOperations {
    static func register(on host: ActionHost) {
        registerApps(host.operations)
        registerFiles(host.operations)
        registerShell(host.operations)
        registerSettings(host.operations)
        registerPIM(host.operations)
    }

    // MARK: Apps and URLs

    static func registerApps(_ registry: OperationRegistry) {
        let lifecycle = AppLifecycle()
        registry.register(OperationSpec(
            name: "app_open", title: "Open an app",
            description: "Launch an app (name, bundle id or path) without bringing it forward, optionally with documents. hidden starts it hidden; new_instance starts a separate copy; fresh_state skips restoring its old windows. Waits up to wait_s for a window. The task's cleanup quits an app it launched.",
            inputSchema: Schema.object([
                "app": Schema.string("Name, bundle id or path"),
                "documents": Schema.array(Schema.string(), description: "Absolute file paths to open in it"),
                "hidden": Schema.boolean(), "new_instance": Schema.boolean(), "fresh_state": Schema.boolean(),
                "wait_s": Schema.number("Wait this long for a window (default 10; 0 to not wait)", minimum: 0, maximum: 60),
            ], required: ["app"]),
            opClass: .appLifecycle, group: .app
        )) { args, context in
            let app = try args.string("app")
            let url = try AppLifecycle.installedApp(app)
            let documents = try args.strings("documents").map { URL(fileURLWithPath: HostPathsCompat.expand($0)) }
            try await context.authorize(PolicyRequest(op: "app_open", opClass: .appLifecycle, args: args.values,
                                                      target: PolicyTarget(bundleID: Bundle(url: url)?.bundleIdentifier, name: app),
                                                      paths: documents.map(\.path)))
            let wait = try args.optionalDouble("wait_s") ?? 10
            let info = try await lifecycle.launch(
                app: app, documents: documents, hidden: try args.bool("hidden"), newInstance: try args.bool("new_instance"),
                freshState: try args.bool("fresh_state"), waitForWindow: wait > 0 ? .milliseconds(Int64(wait * 1000)) : nil,
                ledger: context.ledger)
            return OperationResult(try Support.encode(info), channel: ChannelUse(.data, "workspace.launch"))
        }

        registry.register(OperationSpec(
            name: "app_quit", title: "Quit an app",
            description: "Quit an app gracefully. Reports refused when it asks to save changes; force ends it without saving. Quitting is a 'close' risk.",
            inputSchema: Schema.object(Schema.appProperties.merging(["force": Schema.boolean(), "timeout_s": Schema.number(minimum: 0, maximum: 60)]) { a, _ in a }),
            opClass: .appLifecycle, group: .app, destructive: true
        )) { args, context in
            let app = try Support.runningApp(args)
            try await context.authorize(PolicyRequest(op: "app_quit", opClass: .appLifecycle, args: args.values, target: Support.target(app), risks: [.close]))
            let result = try await lifecycle.quit(pid: app.pid, force: try args.bool("force"), timeout: try Support.seconds(args, "timeout_s", default: 5),
                                                  ledger: context.ledger)
            return OperationResult(try Support.encode(result), channel: ChannelUse(.data, "workspace.terminate"))
        }

        registry.register(OperationSpec(
            name: "app_hide", title: "Hide an app",
            description: "Hide an app without activating anything.",
            inputSchema: Schema.object(Schema.appProperties), opClass: .appLifecycle, group: .app, idempotent: true
        )) { args, context in
            let app = try Support.runningApp(args)
            try await context.authorize(PolicyRequest(op: "app_hide", opClass: .appLifecycle, args: args.values, target: Support.target(app)))
            let hidden = try await lifecycle.hide(pid: app.pid, ledger: context.ledger)
            return OperationResult(["hidden": .bool(hidden), "pid": .number(Double(app.pid))], channel: ChannelUse(.data, "workspace.hide"))
        }

        registry.register(OperationSpec(
            name: "app_unhide", title: "Unhide an app",
            description: "Show a hidden app's windows without bringing it forward.",
            inputSchema: Schema.object(Schema.appProperties), opClass: .appLifecycle, group: .app, idempotent: true
        )) { args, context in
            let app = try Support.runningApp(args)
            try await context.authorize(PolicyRequest(op: "app_unhide", opClass: .appLifecycle, args: args.values, target: Support.target(app)))
            try await lifecycle.unhide(pid: app.pid, activate: false, ledger: context.ledger)
            return OperationResult(["pid": .number(Double(app.pid))], channel: ChannelUse(.data, "workspace.unhide"))
        }

        let opener = URLOpener()
        registry.register(OperationSpec(
            name: "open_url", title: "Open a URL",
            description: "Open a URL (web page, mailto:, an app's own scheme, a file URL) in the background, optionally in a given app (bundle id). A web page goes into a new tab of their running Safari or Chrome, behind the tab they're on.",
            inputSchema: Schema.object(["url": Schema.string(), "app": Schema.string("Bundle id of the app to open it in")], required: ["url"]),
            opClass: .data, group: .app, openWorld: true
        )) { args, context in
            guard let url = URL(string: try args.string("url")), url.scheme != nil else { throw HostError.invalidArguments("url must be an absolute URL") }
            let bundleID = try args.optionalString("app")
            try await context.authorize(PolicyRequest(op: "open_url", opClass: .data, args: args.values, target: bundleID.map { PolicyTarget(bundleID: $0) },
                                                      paths: url.isFileURL ? [url.path] : []))
            // Safari and Chrome bring themselves forward for a link from another app: a web page goes into a new tab
            // of the running browser instead, behind the tab the user is on.
            if let browser = backgroundBrowser(for: url, in: bundleID),
               let opened = try? await BrowserTabs(ledger: context.ledger).open(url, in: browser, keep: true) {
                return OperationResult([
                    "url": .string(url.absoluteString), "handler_bundle_id": .string(browser.bundleID),
                    "launched_handler": false, "frontmost_changed": false, "background_tab": true,
                    "window_id": .number(Double(opened.windowID)), "tab_index": .number(Double(opened.tab.index)),
                ], channel: ChannelUse(.scripting, "apple_event"))
            }
            let result = try await opener.open(url, in: bundleID, background: true, ledger: context.ledger)
            return OperationResult(try Support.encode(result), channel: ChannelUse(.data, "workspace.open_url"))
        }
    }

    /// The scripted browser (Safari or Chrome) an http(s) `url` would open in, when it's running: `app`, or else the
    /// default browser. Nil otherwise (another app, or a browser not running: opening it would show it anyway).
    static func backgroundBrowser(for url: URL, in app: String?) -> Browser? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        let handler = app ?? LSCopyDefaultApplicationURLForURL(url as CFURL, .all, nil)
            .flatMap { Bundle(url: $0.takeRetainedValue() as URL)?.bundleIdentifier }
        // Only with Automation already allowed for it: asking would put a prompt in front of them instead.
        guard let handler, let browser = Browser(bundleID: handler),
              !NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).isEmpty,
              AutomationConsent.status(for: .bundleID(browser.bundleID)) == .granted else { return nil }
        return browser
    }

    // MARK: Files

    static func files(_ context: OperationContext) -> FileOps {
        FileOps(backups: BackupStore.standard(task: context.scope), ledger: context.ledger)
    }

    static func authorizeRead(_ op: String, _ paths: [String], _ args: Arguments, _ context: OperationContext) async throws {
        try await context.authorize(PolicyRequest(op: op, opClass: .fileRead, args: args.values, paths: paths))
    }

    static func authorizeWrite(_ op: String, _ paths: [String], _ args: Arguments, _ context: OperationContext,
                               risks: Set<RiskCategory> = []) async throws {
        try await context.authorize(PolicyRequest(op: op, opClass: .fileWrite, args: args.values, paths: paths, risks: risks))
    }

    static func registerFiles(_ registry: OperationRegistry) {
        let path = Schema.string("Absolute path; ~ is expanded")

        registry.register(OperationSpec(
            name: "file_read", title: "Read a file",
            description: "Read a file as text (or base64 with binary: true), up to limit bytes from offset.",
            inputSchema: Schema.object(["path": path, "binary": Schema.boolean(), "offset": Schema.integer(minimum: 0), "limit": Schema.integer(minimum: 1)], required: ["path"]),
            opClass: .fileRead, group: .data, readOnly: true, idempotent: true
        )) { args, context in
            let target = try args.string("path")
            try await authorizeRead("file_read", [target], args, context)
            let limit = try args.optionalInt("limit") ?? (1 << 20)
            let contents = try args.bool("binary")
                ? try files(context).readData(target, offset: try args.optionalInt("offset") ?? 0, limit: limit)
                : try files(context).readText(target, limit: limit)
            return OperationResult(try Support.encode(contents), channel: ChannelUse(.data, "file.read"))
        }

        registry.register(OperationSpec(
            name: "file_write", title: "Write a file",
            description: "Write text (or base64 data) to a file atomically, or append. An existing file is backed up first so the change can be undone.",
            inputSchema: Schema.object([
                "path": path, "text": Schema.string(), "data": Schema.string("Base64 bytes, instead of text"),
                "append": Schema.boolean(), "create_directories": Schema.boolean(),
            ], required: ["path"]),
            opClass: .fileWrite, group: .data
        )) { args, context in
            let target = try args.string("path")
            try await authorizeWrite("file_write", [target], args, context)
            let ops = files(context)
            let create = try args.bool("create_directories")
            let append = try args.bool("append")
            let change: FileChange
            if let base64 = try args.optionalString("data") {
                guard let data = Data(base64Encoded: base64) else { throw HostError.invalidArguments("data must be base64") }
                change = append ? try ops.append(target, data: data, createDirectories: create) : try ops.write(target, data: data, createDirectories: create)
            } else {
                let text = try args.string("text")
                change = append ? try ops.append(target, text: text, createDirectories: create) : try ops.write(target, text: text, createDirectories: create)
            }
            return OperationResult(try Support.encode(change), channel: ChannelUse(.data, "file.write"))
        }

        registry.register(OperationSpec(
            name: "file_list", title: "List a folder",
            description: "A folder's entries, optionally recursive and with hidden files.",
            inputSchema: Schema.object(["path": path, "recursive": Schema.boolean(), "include_hidden": Schema.boolean(), "limit": Schema.integer(minimum: 1)], required: ["path"]),
            opClass: .fileRead, group: .data, readOnly: true, idempotent: true
        )) { args, context in
            let target = try args.string("path")
            try await authorizeRead("file_list", [target], args, context)
            let listing = try files(context).list(target, recursive: try args.bool("recursive"), includeHidden: try args.bool("include_hidden"),
                                                  limit: try args.optionalInt("limit") ?? 1000)
            return OperationResult(try Support.encode(listing), channel: ChannelUse(.data, "file.list"))
        }

        registry.register(OperationSpec(
            name: "file_stat", title: "Describe a file",
            description: "Whether a path exists, its kind, size, dates and permissions.",
            inputSchema: Schema.object(["path": path], required: ["path"]), opClass: .fileRead, group: .data, readOnly: true, idempotent: true
        )) { args, context in
            let target = try args.string("path")
            try await authorizeRead("file_stat", [target], args, context)
            return OperationResult(try Support.encode(try files(context).stat(target)), channel: ChannelUse(.data, "file.stat"))
        }

        registry.register(OperationSpec(
            name: "file_move", title: "Move or copy a file",
            description: "Move (or copy, with copy: true) a file or folder. Undoable.",
            inputSchema: Schema.object(["from": path, "to": path, "copy": Schema.boolean(), "overwrite": Schema.boolean(), "create_directories": Schema.boolean()],
                                       required: ["from", "to"]),
            opClass: .fileWrite, group: .data
        )) { args, context in
            let from = try args.string("from"), to = try args.string("to")
            try await authorizeWrite("file_move", [from, to], args, context)
            let ops = files(context)
            let overwrite = try args.bool("overwrite"), create = try args.bool("create_directories")
            let change = try args.bool("copy") ? try ops.copy(from, to: to, overwrite: overwrite, createDirectories: create)
                                               : try ops.move(from, to: to, overwrite: overwrite, createDirectories: create)
            return OperationResult(try Support.encode(change), channel: ChannelUse(.data, "file.move"))
        }

        registry.register(OperationSpec(
            name: "file_trash", title: "Move a file to the Trash",
            description: "Move a file or folder to the Trash (a 'delete' risk). Undo puts it back.",
            inputSchema: Schema.object(["path": path], required: ["path"]), opClass: .fileWrite, group: .data, destructive: true
        )) { args, context in
            let target = try args.string("path")
            try await authorizeWrite("file_trash", [target], args, context, risks: [.delete])
            return OperationResult(try Support.encode(try files(context).trash(target)), channel: ChannelUse(.data, "file.trash"))
        }

        registry.register(OperationSpec(
            name: "file_mkdir", title: "Make a folder",
            description: "Create a folder (and its parents).",
            inputSchema: Schema.object(["path": path], required: ["path"]), opClass: .fileWrite, group: .data, idempotent: true
        )) { args, context in
            let target = try args.string("path")
            try await authorizeWrite("file_mkdir", [target], args, context)
            return OperationResult(try Support.encode(try files(context).createDirectory(target)), channel: ChannelUse(.data, "file.mkdir"))
        }

        registry.register(OperationSpec(
            name: "file_search", title: "Find files",
            description: "Find files with Spotlight by name and/or content, or a raw Spotlight query, within only_in folders.",
            inputSchema: Schema.object([
                "name": Schema.string(), "content": Schema.string(), "query": Schema.string("A raw mdfind query"),
                "only_in": Schema.array(Schema.string()), "limit": Schema.integer(minimum: 1, maximum: 5000),
            ]),
            opClass: .fileRead, group: .data, readOnly: true, idempotent: true
        )) { args, context in
            let roots = try args.strings("only_in")
            try await authorizeRead("file_search", roots, args, context)
            let query = FileSearchQuery(name: try args.optionalString("name"), content: try args.optionalString("content"),
                                        rawQuery: try args.optionalString("query"), onlyIn: roots, limit: try args.optionalInt("limit") ?? 200)
            return OperationResult(try Support.encode(try await files(context).search(query)), channel: ChannelUse(.data, "spotlight"))
        }
    }

    // MARK: Shell

    static func registerShell(_ registry: OperationRegistry) {
        let shell = Shell()
        registry.register(OperationSpec(
            name: "shell_run", title: "Run a command",
            description: "Run a command in the host's own process group (never in a Terminal window): argv runs directly; command runs through zsh -lc. The environment is scrubbed of secrets unless passed in env. Returns exit_code, stdout, stderr and timed_out.",
            inputSchema: Schema.object([
                "argv": Schema.array(Schema.string(), minItems: 1), "command": Schema.string("A zsh command line"),
                "cwd": Schema.string(), "env": ["type": "object"], "stdin": Schema.string(),
                "timeout_s": Schema.number(minimum: 0.1, maximum: 3600), "output_limit": Schema.integer(minimum: 0),
            ]),
            opClass: .shell, group: .data, destructive: true, openWorld: true
        )) { args, context in
            let command: ShellCommand
            if let line = try args.optionalString("command") { command = .loginShell(line) }
            else {
                let argv = try args.strings("argv")
                guard !argv.isEmpty else { throw HostError.invalidArguments("Give argv or command") }
                command = .argv(argv)
            }
            let cwd = try args.optionalString("cwd")
            try await context.authorize(PolicyRequest(op: "shell_run", opClass: .shell, args: args.values, paths: cwd.map { [$0] } ?? []))
            let env = (args["env"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
            let result = try await shell.run(command, cwd: cwd, env: env, stdin: try args.optionalString("stdin").map { Data($0.utf8) },
                                             timeout: try Support.seconds(args, "timeout_s", default: 60),
                                             outputLimit: try args.optionalInt("output_limit") ?? (1 << 20))
            return OperationResult(try Support.encode(result), channel: ChannelUse(.data, "shell"))
        }
    }

    // MARK: Settings and the clipboard

    static func registerSettings(_ registry: OperationRegistry) {
        let defaults = Defaults()
        registry.register(OperationSpec(
            name: "defaults_read", title: "Read a setting",
            description: "Read an app's or the system's preference (defaults) for the current user: one key, or the whole domain.",
            inputSchema: Schema.object(["domain": Schema.string("Such as com.apple.finder or NSGlobalDomain"), "key": Schema.string()], required: ["domain"]),
            opClass: .data, group: .data, readOnly: true, idempotent: true
        )) { args, context in
            let domain = try args.string("domain")
            try await context.authorize(PolicyRequest(op: "defaults_read", opClass: .data, args: args.values, target: PolicyTarget(bundleID: domain)))
            if let key = try args.optionalString("key") {
                return OperationResult(["domain": .string(domain), "key": .string(key), "value": try defaults.read(domain: domain, key: key) ?? .null],
                                       channel: ChannelUse(.data, "defaults"))
            }
            return OperationResult(["domain": .string(domain), "values": .object(try defaults.read(domain: domain))], channel: ChannelUse(.data, "defaults"))
        }

        registry.register(OperationSpec(
            name: "defaults_write", title: "Change a setting",
            description: "Write (or delete, with value null) a preference for the current user. The old value is kept so the change can be undone. Apps may need relaunching to see it.",
            inputSchema: Schema.object(["domain": Schema.string(), "key": Schema.string(), "value": Schema.any("Any JSON; {\"$date\": iso}, {\"$data\": base64}, {\"$real\": n} for plist types")],
                                       required: ["domain", "key"]),
            opClass: .data, group: .data
        )) { args, context in
            let domain = try args.string("domain"), key = try args.string("key")
            try await context.authorize(PolicyRequest(op: "defaults_write", opClass: .data, args: args.values, target: PolicyTarget(bundleID: domain)))
            let change = try defaults.write(domain: domain, key: key, value: args["value"], ledger: context.ledger)
            return OperationResult(try Support.encode(change), channel: ChannelUse(.data, "defaults"))
        }

        registry.register(OperationSpec(
            name: "clipboard_read", title: "Read the clipboard",
            description: "The clipboard's text. macOS may require the user's consent to read it.",
            inputSchema: Schema.object([:]), opClass: .data, group: .data, readOnly: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "clipboard_read", opClass: .data, args: args.values))
            return OperationResult(["text": try Clipboard().readText().map(JSONValue.string) ?? .null], channel: ChannelUse(.data, "pasteboard"))
        }

        registry.register(OperationSpec(
            name: "clipboard_write", title: "Put text on the clipboard",
            description: "Put text on the clipboard. The previous clipboard is saved and restored by cleanup.",
            inputSchema: Schema.object(["text": Schema.string()], required: ["text"]), opClass: .data, group: .data
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "clipboard_write", opClass: .data, args: args.values))
            let change = try Clipboard().writeText(try args.string("text"), ledger: context.ledger)
            return OperationResult(try Support.encode(change), channel: ChannelUse(.data, "pasteboard"))
        }

        registry.register(OperationSpec(
            name: "system_state", title: "System state",
            description: "Whether the screen is locked, how long the user has been idle, displays, power and battery, and Focus.",
            inputSchema: Schema.object([:]), opClass: .observe, group: .system, readOnly: true
        )) { _, _ in
            OperationResult(try Support.encode(SystemState.snapshot()))
        }
    }

    // MARK: Calendars, reminders, contacts

    static func registerPIM(_ registry: OperationRegistry) {
        registry.register(OperationSpec(
            name: "calendar_events", title: "Find calendar events",
            description: "Events between from and to (ISO 8601), optionally filtered by calendar ids, title or location. Needs calendar access granted to the host.",
            inputSchema: Schema.object([
                "from": Schema.string(), "to": Schema.string(), "calendar_ids": Schema.array(Schema.string()),
                "title_contains": Schema.string(), "location_contains": Schema.string(), "limit": Schema.integer(minimum: 1),
            ], required: ["from", "to"]),
            opClass: .data, group: .data, readOnly: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "calendar_events", opClass: .data, args: args.values))
            let filter = EventFilter(calendarIDs: try args.strings("calendar_ids"), titleContains: try args.optionalString("title_contains"),
                                     locationContains: try args.optionalString("location_contains"), limit: try args.optionalInt("limit") ?? 200)
            let events = try CalendarStore().events(from: try Support.date(try args.string("from"), key: "from"),
                                                    to: try Support.date(try args.string("to"), key: "to"), filter: filter)
            return OperationResult(["events": try Support.encode(events)], channel: ChannelUse(.data, "eventkit"))
        }

        registry.register(OperationSpec(
            name: "calendar_create_event", title: "Create a calendar event",
            description: "Create an event (start and end in ISO 8601). Undo removes it.",
            inputSchema: Schema.object([
                "title": Schema.string(), "start": Schema.string(), "end": Schema.string(), "all_day": Schema.boolean(),
                "calendar_id": Schema.string(), "location": Schema.string(), "notes": Schema.string(), "url": Schema.string(),
                "alert_minutes_before": Schema.array(Schema.integer()),
            ], required: ["title", "start", "end"]),
            opClass: .data, group: .data
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "calendar_create_event", opClass: .data, args: args.values))
            var draft = EventDraft(title: try args.string("title"), start: try Support.date(try args.string("start"), key: "start"),
                                   end: try Support.date(try args.string("end"), key: "end"), allDay: try args.bool("all_day"),
                                   calendarID: try args.optionalString("calendar_id"), location: try args.optionalString("location"),
                                   notes: try args.optionalString("notes"))
            draft.url = try args.optionalString("url").flatMap(URL.init(string:))
            draft.alertMinutesBefore = (args["alert_minutes_before"]?.arrayValue ?? []).compactMap(\.intValue)
            let event = try CalendarStore().createEvent(draft, ledger: context.ledger)
            return OperationResult(try Support.encode(event), channel: ChannelUse(.data, "eventkit"))
        }

        registry.register(OperationSpec(
            name: "reminders_list", title: "Find reminders",
            description: "Reminders, optionally by list, due range or title; completed ones only when asked.",
            inputSchema: Schema.object([
                "list_ids": Schema.array(Schema.string()), "include_completed": Schema.boolean(), "due_from": Schema.string(),
                "due_to": Schema.string(), "title_contains": Schema.string(), "limit": Schema.integer(minimum: 1),
            ]),
            opClass: .data, group: .data, readOnly: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "reminders_list", opClass: .data, args: args.values))
            let filter = ReminderFilter(listIDs: try args.strings("list_ids"), includeCompleted: try args.bool("include_completed"),
                                        dueFrom: try args.optionalString("due_from").map { try Support.date($0, key: "due_from") },
                                        dueTo: try args.optionalString("due_to").map { try Support.date($0, key: "due_to") },
                                        titleContains: try args.optionalString("title_contains"), limit: try args.optionalInt("limit") ?? 200)
            return OperationResult(["reminders": try Support.encode(try await RemindersStore().reminders(filter))], channel: ChannelUse(.data, "eventkit"))
        }

        registry.register(OperationSpec(
            name: "reminders_create", title: "Create a reminder",
            description: "Create a reminder, optionally due at a date (ISO 8601). Undo removes it.",
            inputSchema: Schema.object(["title": Schema.string(), "notes": Schema.string(), "due": Schema.string(), "list_id": Schema.string(),
                                        "priority": Schema.integer(minimum: 0, maximum: 9)], required: ["title"]),
            opClass: .data, group: .data
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "reminders_create", opClass: .data, args: args.values))
            let due = try args.optionalString("due")
            let draft = ReminderDraft(title: try args.string("title"), notes: try args.optionalString("notes"),
                                      due: try due.map { try Support.date($0, key: "due") }, dueIsDay: due.map { $0.count == 10 } ?? false,
                                      listID: try args.optionalString("list_id"), priority: try args.optionalInt("priority") ?? 0)
            return OperationResult(try Support.encode(try RemindersStore().createReminder(draft, ledger: context.ledger)), channel: ChannelUse(.data, "eventkit"))
        }

        registry.register(OperationSpec(
            name: "contacts_search", title: "Find contacts",
            description: "Contacts matching a name, email or phone number.",
            inputSchema: Schema.object(["name": Schema.string(), "email": Schema.string(), "phone": Schema.string(), "limit": Schema.integer(minimum: 1, maximum: 200)]),
            opClass: .data, group: .data, readOnly: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "contacts_search", opClass: .data, args: args.values))
            let query = ContactQuery(name: try args.optionalString("name"), email: try args.optionalString("email"),
                                     phone: try args.optionalString("phone"), limit: try args.optionalInt("limit") ?? 25)
            return OperationResult(["contacts": .array(try ContactsStore().search(query).map(\.json))], channel: ChannelUse(.data, "contacts"))
        }
    }
}

/// `~` expansion for operation arguments (the trust core's helper, without importing its storage paths here).
enum HostPathsCompat {
    static func expand(_ path: String) -> String { HostPaths.expand(path) }
}
