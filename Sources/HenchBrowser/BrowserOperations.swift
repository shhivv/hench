import AppKit
import Foundation
import HostEngine
import HostKit

/// The `web_*` operations: Claude uses Hench's own browser (`HenchBrowser`), which needs no screen, so they work while
/// the computer is locked and never touch what the person sees. Reading carries no risk; a click or Return that
/// submits a form, or a control whose label sends, buys, books or deletes, asks the person first, as other risky
/// actions do. Passwords are never read, and Claude never types one: the person signs in from their iPhone
/// (`request_sign_in`, when `phoneSignIn`) or in the browser on the computer.
public enum BrowserOperations {
    public static let open = "web_open", read = "web_read", click = "web_click", type = "web_type", select = "web_select",
                      scroll = "web_scroll", back = "web_back", forward = "web_forward", snapshot = "web_snapshot"
    public static let names = [open, read, click, type, select, scroll, back, forward, snapshot]
    /// How steps and approvals name it.
    public static let appName = "Hench’s browser"
    static let target = PolicyTarget(name: "Hench's browser")
    static let channel = ChannelUse(.data, "hench_browser")

    /// `phoneSignIn`: `request_sign_in` is offered, so a sign-in is asked of the person's iPhone first.
    public static func register(_ registry: OperationRegistry, phoneSignIn: Bool = false,
                                browser: @escaping @Sendable @MainActor () -> HenchBrowser = { HenchBrowser.shared }) {
        let readArgument: [String: JSONValue] = ["read": Schema.boolean("Include the page as it is afterwards (default true)")]

        registry.register(OperationSpec(
            name: open, title: "Open a page in Hench's browser",
            description: """
            Open an http or https page in Hench's own browser: it runs inside Hench, needs no screen (it works while their \
            computer is locked) and never shows them anything. It has its own sign-ins, apart from their Safari and \
            Chrome. Returns the page as web_read reads it. Prefer this to their browsers for anything on the web.
            """,
            inputSchema: Schema.object(["url": Schema.string("The page"), "read": Schema.boolean("Include the page (default true)")], required: ["url"]),
            opClass: .data, group: .data, openWorld: true
        )) { args, context in
            let text = try args.string("url").trimmingCharacters(in: .whitespaces)
            guard let url = URL(string: text.contains("://") ? text : "https://" + text), url.scheme == "https" || url.scheme == "http" else {
                throw HostError.invalidArguments("url must be an http or https address")
            }
            try await context.authorize(PolicyRequest(op: open, opClass: .data, args: args.values, target: target))
            _ = try await browser().open(url)
            return try await result(browser(), phoneSignIn: phoneSignIn, read: args.bool("read", default: true))
        }

        registry.register(OperationSpec(
            name: read, title: "Read the page in Hench's browser",
            description: """
            The page in Hench's browser as compact text: its words, and each link, button and field as a line with a ref \
            ([e12] button "Send"), its name, and its value. Password fields only say (filled) or (empty). Long pages come \
            in parts: pass next as from for more. Refs last while the page does; after it changes, read again.
            """,
            inputSchema: Schema.object(["from": Schema.integer("The line to start from (next from the last read)", minimum: 0),
                                        "max_chars": Schema.integer("About how much to return (default 8000)", minimum: 500, maximum: 40000)]),
            opClass: .observe, group: .data, readOnly: true, idempotent: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: read, opClass: .observe, args: args.values, target: target))
            let page = try await browser().read(from: try args.optionalInt("from") ?? 0, limit: try args.optionalInt("max_chars") ?? 8000)
            return OperationResult(.object(pageJSON(page, dialogs: await browser().takeDialogs(), phoneSignIn: phoneSignIn)), channel: channel)
        }

        registry.register(OperationSpec(
            name: click, title: "Click in Hench's browser",
            description: """
            Click a link, button or other control on the page in Hench's browser, by its ref from web_read. Clicking \
            something that submits a form, or whose label sends, buys, books or deletes, asks them on their phone first.
            """,
            inputSchema: Schema.object(["ref": Schema.string("The ref, like e12")].merging(readArgument) { $1 }, required: ["ref"]),
            opClass: .act, group: .data
        )) { args, context in
            let ref = try args.string("ref")
            let control = try await browser().inspect(ref)
            if control.disabled { throw HostError(.invalidArguments, "“\(control.name)” is disabled on the page right now") }
            let host = await browser().host
            var request = PolicyRequest(op: click, opClass: .act, args: args.values, target: target, elementLabel: control.name,
                                        risks: risks(control, submitting: control.submits))
            request.action = "Click “\(String(control.name.prefix(80)))” on \(host)"
            try await context.authorize(request)
            try await browser().click(ref)
            return try await result(browser(), phoneSignIn: phoneSignIn, read: args.bool("read", default: true))
        }

        registry.register(OperationSpec(
            name: type, title: "Type in Hench's browser",
            description: """
            Type into a text field on the page in Hench's browser, by its ref from web_read, replacing what's in it \
            (clear false adds to it). submit true then presses Return, which submits most forms: if that sends, buys, \
            books or deletes, it asks them on their phone first. Never a password: they sign in themselves.
            """,
            inputSchema: Schema.object([
                "ref": Schema.string("The field's ref, like e12"), "text": Schema.string("What to type"),
                "clear": Schema.boolean("Replace what's in the field (default true)"), "submit": Schema.boolean("Press Return after"),
            ].merging(readArgument) { $1 }, required: ["ref", "text"]),
            opClass: .act, group: .data
        )) { args, context in
            let ref = try args.string("ref"), text = try args.string("text"), submit = try args.bool("submit")
            let control = try await browser().inspect(ref)
            let host = await browser().host
            if control.role == "password" {
                throw HostError(.policyDenied, phoneSignIn ? """
                That's a password field. You never type passwords: call request_sign_in, and they sign in to \(host) \
                from their iPhone. Only if no iPhone can answer, or the site only offers a passkey, ask them to sign in \
                in Hench's browser (on their computer, in Hench: Window › Hench's Browser), then to text you again.
                """ : """
                That's a password field. Hench never types passwords: ask them to sign in to \(host) in Hench's browser \
                (on their computer, in Hench: Window › Hench's Browser), then to text you again.
                """)
            }
            guard control.isTextField else { throw HostError.invalidArguments("“\(control.name)” isn't a text field: click it, or use web_select") }
            var request = PolicyRequest(op: type, opClass: .act, args: args.values, target: target, elementLabel: submit ? control.name : nil,
                                        risks: submit ? risks(control, submitting: true) : [])
            if submit { request.action = "Submit “\(String(control.name.prefix(80)))” on \(host)" }
            try await context.authorize(request)
            try await browser().type(ref, text: text, clear: try args.bool("clear", default: true), submit: submit)
            return try await result(browser(), phoneSignIn: phoneSignIn, read: args.bool("read", default: submit))
        }

        registry.register(OperationSpec(
            name: select, title: "Choose in Hench's browser",
            description: "Choose an option of a list (a select) on the page in Hench's browser, by the list's ref and the option's label or value. For other menus, click.",
            inputSchema: Schema.object([
                "ref": Schema.string("The list's ref"), "option": Schema.string("The option's label or value"),
                "options": Schema.array(Schema.string(), description: "Several, for a list that takes more than one"),
            ].merging(readArgument) { $1 }, required: ["ref"]),
            opClass: .act, group: .data
        )) { args, context in
            let ref = try args.string("ref")
            let wanted = try args.strings("options") + (try args.optionalString("option").map { [$0] } ?? [])
            guard !wanted.isEmpty else { throw HostError.invalidArguments("Say which option") }
            let control = try await browser().inspect(ref)
            try await context.authorize(PolicyRequest(op: select, opClass: .act, args: args.values, target: target, elementLabel: control.name))
            let chosen = try await browser().select(ref, wanted)
            var output = try await result(browser(), phoneSignIn: phoneSignIn, read: args.bool("read", default: false))
            output.structured = merge(output.structured, ["chosen": .array(chosen.map(JSONValue.string))])
            return output
        }

        registry.register(OperationSpec(
            name: scroll, title: "Scroll in Hench's browser",
            description: "Scroll the page in Hench's browser by screens (direction down or up), or a ref into view, for pages that load more as they scroll.",
            inputSchema: Schema.object([
                "direction": Schema.string("down (default) or up", enum: ["down", "up"]), "pages": Schema.number("How many screens (default 1)", minimum: 0.1, maximum: 20),
                "ref": Schema.string("Bring this ref into view instead"),
            ].merging(readArgument) { $1 }),
            opClass: .act, group: .data, idempotent: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: scroll, opClass: .act, args: args.values, target: target))
            let position = try await browser().scroll(ref: try args.optionalString("ref"), up: try args.optionalString("direction") == "up",
                                                      pages: try args.optionalDouble("pages") ?? 1)
            var output = try await result(browser(), phoneSignIn: phoneSignIn, read: args.bool("read", default: true))
            output.structured = merge(output.structured, ["scroll_y": .number(Double(position.y)), "page_height": .number(Double(position.height))])
            return output
        }

        for (name, title, forward) in [(back, "Go back in Hench's browser", false), (forward, "Go forward in Hench's browser", true)] {
            registry.register(OperationSpec(
                name: name, title: title,
                description: "\(forward ? "Forward" : "Back") one page in Hench's browser's history.",
                inputSchema: Schema.object(readArgument), opClass: .act, group: .data
            )) { args, context in
                try await context.authorize(PolicyRequest(op: name, opClass: .act, args: args.values, target: target))
                let moved = forward ? try await browser().forward() : try await browser().back()
                guard moved else { throw HostError(.invalidArguments, "There's no page to go \(forward ? "forward" : "back") to") }
                return try await result(browser(), phoneSignIn: phoneSignIn, read: args.bool("read", default: true))
            }
        }

        registry.register(OperationSpec(
            name: snapshot, title: "A picture of Hench's browser",
            description: "A picture of what the page in Hench's browser shows, for what its text doesn't say (a chart, a layout, an image).",
            inputSchema: Schema.object([:]), opClass: .observe, group: .data, readOnly: true, idempotent: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: snapshot, opClass: .observe, args: args.values, target: target))
            let image = try await browser().snapshot(maxSide: 1280)
            guard let png = await png(image) else { throw HostError(.commandFailed, "Hench's browser couldn't take the picture") }
            let page = await (url: browser().url, title: browser().title)
            return OperationResult(["url": .string(page.url), "title": .string(page.title),
                                    "width": .number(Double(image.size.width)), "height": .number(Double(image.size.height))],
                                   images: [png], channel: channel)
        }
    }

    // MARK: Risks

    /// Words that book something, beyond the ones every app uses for buying (`RiskCategory.purchase`).
    static let bookingPhrases = ["book", "book now", "reserve", "confirm booking", "complete booking", "confirm reservation"]

    /// Risks of acting on a control: its own label, and, when it submits a form, the form and its submit button.
    static func risks(_ control: HenchBrowser.Control, submitting: Bool) -> Set<RiskCategory> {
        var texts = [control.name]
        if submitting { texts += [control.form, control.submitLabel] }
        var risks: Set<RiskCategory> = []
        for text in texts where !text.isEmpty {
            let words = text.replacingOccurrences(of: "/", with: " ").replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            risks.formUnion(RiskCategory.of(label: words))
            if bookingPhrases.contains(where: { words.range(of: "\\b\(NSRegularExpression.escapedPattern(for: $0))\\b",
                                                            options: [.regularExpression, .caseInsensitive]) != nil }) {
                risks.insert(.purchase)
            }
        }
        return risks
    }

    // MARK: Results

    @MainActor
    static func result(_ browser: HenchBrowser, phoneSignIn: Bool = false, read: Bool) async throws -> OperationResult {
        var output: [String: JSONValue] = ["url": .string(browser.url), "title": .string(browser.title)]
        if read {
            output = pageJSON(try await browser.read(limit: 6000), dialogs: [], phoneSignIn: phoneSignIn)
        }
        let dialogs = browser.takeDialogs()
        if !dialogs.isEmpty { output["dialogs"] = .array(dialogs.map(JSONValue.string)) }
        return OperationResult(.object(output), channel: channel)
    }

    static func pageJSON(_ page: HenchBrowser.Page, dialogs: [String], phoneSignIn: Bool = false) -> [String: JSONValue] {
        var output: [String: JSONValue] = [
            "url": .string(page.url), "title": .string(page.title), "page": .string(page.text),
            "scroll": .string("\(page.scrollY) of \(max(page.height - page.viewport, 0)) px scrolled"),
        ]
        if let next = page.next { output["next"] = .number(Double(next)) }
        if !dialogs.isEmpty { output["dialogs"] = .array(dialogs.map(JSONValue.string)) }
        if let site = page.signIn {
            output["sign_in"] = .string(phoneSignIn ? """
            This page asks to sign in to \(site). If the task needs it, don't type in the form: call request_sign_in \
            with why, and they sign in from their iPhone (even while their computer is locked); you hear only whether \
            it worked. Only if no iPhone can answer, or the site only offers a passkey: ask them to sign in to \(site) \
            in Hench's browser (on their computer, in Hench: Window › Hench's Browser) and to text you when they have, or, \
            while their computer is unlocked, use their own browser if they're signed in there.
            """ : """
            This page asks to sign in to \(site). If the task needs it, don't try: ask them to sign in to \(site) in \
            Hench's browser (on their computer, in Hench: Window › Hench's Browser) and to text you when they have. While \
            their computer is unlocked you may instead use their own browser, if they're signed in there.
            """)
        }
        return output
    }

    static func merge(_ value: JSONValue, _ extra: [String: JSONValue]) -> JSONValue {
        var object = value.objectValue ?? [:]
        for (key, item) in extra { object[key] = item }
        return .object(object)
    }

    @MainActor
    static func png(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}
