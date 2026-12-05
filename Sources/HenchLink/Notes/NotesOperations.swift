import AppKit
import Foundation
import HostEngine
import HostKit
import MacScripting

/// Their notes, in Notes on the Mac, kept the way they'd keep them themselves: `notes_write` jots something down in a
/// new note, or adds it to one they keep (a list, a running note), and `notes_read` finds their notes and reads one.
/// Both work through the Notes app (Automation for Notes), started hidden when it isn't running, so nothing comes to
/// the front. Writing asks nothing first: it only adds what they asked to keep, where they can see it. It never
/// rewrites a note with pictures or files in it (Notes could drop them), nor a locked one.
public enum NotesOperations {
    public static let read = "notes_read", write = "notes_write"
    public static let names = [read, write]
    public static let bundleID = "com.apple.Notes"
    static let target = PolicyTarget(bundleID: bundleID, name: "Notes")
    static let channel = ChannelUse(.data, "notes")
    /// The most notes a search returns, how much of each, and how much of one note it reads.
    static let mostFound = 20, snippet = 200, mostText = 20_000
    static let mostWrite = 20_000

    /// Runs a script in Notes and gives its answer (`nil`: the real Notes).
    public typealias Scripter = @Sendable (String) async throws -> JSONValue

    public static func register(_ registry: OperationRegistry, runner: AppleEventRunner = AppleEventRunner(), scripter: Scripter? = nil) {
        let run: Scripter = scripter ?? { source in try await runInNotes(source, runner: runner) }

        registry.register(OperationSpec(
            name: read, title: "Read notes",
            description: """
            Their notes in Notes. With nothing else, the ones they changed most recently. search: words to find in \
            their notes' titles and text. note: a note's id (from a search) or its exact title: that note's whole text. \
            Each note has an id for notes_write.
            """,
            inputSchema: Schema.object([
                "search": Schema.string("Words to find in their notes"),
                "note": Schema.string("A note's id, or its exact title, to read it whole"),
            ]),
            opClass: .observe, group: .data, readOnly: true, idempotent: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: read, opClass: .observe, args: args.values, target: target))
            if let ref = try args.optionalString("note")?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty {
                guard let note = Scripts.note(from: try await run(Scripts.read(ref)), textLimit: mostText) else {
                    throw HostError(.scriptError, "Notes' answer about the note didn't read as expected.")
                }
                return OperationResult(["note": note], channel: channel)
            }
            let search = try args.optionalString("search")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let stamps = Scripts.stamps(from: try await run(Scripts.list(matching: search)))
            let newest = stamps.sorted { $0.modified > $1.modified }.prefix(mostFound).map(\.id)
            guard !newest.isEmpty else {
                return OperationResult(["notes": [], "note": .string(search.map { "No note has “\($0)”." } ?? "They have no notes.")],
                                       channel: channel)
            }
            let notes = Scripts.notes(from: try await run(Scripts.details(Array(newest))), textLimit: snippet)
            return OperationResult(["notes": .array(notes)], channel: channel)
        }

        registry.register(OperationSpec(
            name: write, title: "Write in Notes",
            description: """
            Jot something down in Notes, as they would: a new note (title, then text), or, with note, added to the end \
            of one they keep (a shopping list, a running note: its id from notes_read, or its exact title). Lines \
            starting with "- " become a list. folder: a folder for a new note (made if they have none by that name).
            """,
            inputSchema: Schema.object([
                "text": Schema.string("What to write"),
                "title": Schema.string("A new note's title (its first line, in bold)"),
                "note": Schema.string("To add to a note instead: its id from notes_read, or its exact title"),
                "folder": Schema.string("A folder for a new note"),
            ], required: ["text"]),
            opClass: .data, group: .data
        )) { args, context in
            let text = try args.string("text").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw HostError(.invalidArguments, "Say what to write.") }
            guard text.count <= mostWrite else { throw HostError(.invalidArguments, "That's too long for one note: split it.") }
            let title = try args.optionalString("title")?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            let ref = try args.optionalString("note")?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            let folder = try args.optionalString("folder")?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            var request = PolicyRequest(op: write, opClass: .data, args: args.values, target: target)
            request.action = ref.map { "Add to the note “\(Self.trim($0))”" } ?? "Make a note\(title.map { " “\(Self.trim($0))”" } ?? "")"
            try await context.authorize(request)
            let html = HTML.body(text, title: ref == nil ? title : nil)
            let answer = try await run(ref.map { Scripts.append(html, to: $0) } ?? Scripts.create(html, folder: folder))
            guard let fields = answer.arrayValue, fields.count >= 3 else {
                throw HostError(.scriptError, "Notes' answer about the note didn't read as expected.")
            }
            return OperationResult([
                ref == nil ? "made" : "added_to": true,
                "id": fields[0], "title": fields[1], "folder": fields[2],
            ], channel: channel)
        }
    }

    static func trim(_ text: String, _ most: Int = 60) -> String {
        text.count > most ? String(text.prefix(most - 1)) + "…" : text
    }

    // MARK: Notes

    /// Runs `source` in Notes: started hidden first if it isn't running, as macOS can only send it events then.
    static func runInNotes(_ source: String, runner: AppleEventRunner) async throws -> JSONValue {
        try await HiddenApp.ensureRunning(bundleID, name: "Notes")
        switch AutomationConsent.status(for: .bundleID(bundleID)) {
        case .granted, .unknown, .notRunning:
            break
        case .denied:
            throw HostError(.consentRequired, "They refused Hench control of Notes: they can allow it in System Settings › Privacy & Security › Automation")
        default:
            throw HostError(.consentRequired, "Hench isn't allowed to use Notes yet: they can allow it in Hench's Settings on their Mac")
        }
        do {
            return try await runner.run(source, language: .appleScript, target: .bundleID(bundleID), timeout: 45).value
        } catch {
            throw explain(HostError.from(error))
        }
    }

    /// A failure as the person should hear it.
    static func explain(_ error: HostError) -> HostError {
        switch error.details?["number"]?.intValue {
        case Scripts.Failure.noNote.rawValue, -1728:
            return HostError(.notFound, "There's no such note. Find it with notes_read, by searching.")
        case Scripts.Failure.attachments.rawValue:
            return HostError(.commandFailed, "That note has pictures or files in it, which Notes could lose if Hench adds to it. Make a new note instead.")
        case Scripts.Failure.locked.rawValue:
            return HostError(.permissionDenied, "That note is locked. Make a new note instead, or ask them to unlock it.")
        case -1743, -1744:
            return HostError(.consentRequired, "Hench isn't allowed to use Notes yet: they can allow it in Hench's Settings on their Mac")
        default: break
        }
        switch error.code {
        case .timeout: return HostError(.timeout, "Notes took too long to answer. Try again.")
        case .scriptError: return HostError(.scriptError, "Notes couldn't do that: \(error.message)", details: error.details)
        default: return error
        }
    }

    /// The scripts, and what they answer.
    enum Scripts {
        /// Errors the scripts raise themselves.
        enum Failure: Int {
            case noNote = 6501, attachments = 6502, locked = 6503
        }

        /// Notes outside Recently Deleted: `every note` includes it.
        static let deleted = "Recently Deleted"

        /// `note` as an id ("x-coredata://…") or an exact title, in `n`; the newest when titles repeat.
        static func find(_ variable: String) -> String {
            """
            		if \(variable) starts with "x-coredata://" then
            			set n to note id \(variable)
            		else
            			set hits to (notes whose name is \(variable))
            			set n to missing value
            			repeat with candidate in hits
            				if name of container of candidate is not \(AppleScriptLiteral.string(deleted)) then
            					if n is missing value then
            						set n to contents of candidate
            					else if modification date of candidate > modification date of n then
            						set n to contents of candidate
            					end if
            				end if
            			end repeat
            			if n is missing value then error "No such note" number \(Failure.noNote.rawValue)
            		end if
            """
        }

        /// Every note's id and when it last changed (only those with `search` in their title or text).
        static func list(matching search: String?) -> String {
            let filter = search.flatMap { $0.isEmpty ? nil : $0 }
            let whose = filter.map { _ in " whose (name contains v1 or plaintext contains v1)" } ?? ""
            return """
            on run
            	\(filter.map { "set v1 to \(AppleScriptLiteral.string($0))" } ?? "")
            	tell application "Notes"
            		set theIDs to id of every note\(whose)
            		set theDates to modification date of every note\(whose)
            	end tell
            	return {theIDs, theDates}
            end run
            """
        }

        static func stamps(from value: JSONValue) -> [(id: String, modified: Date)] {
            guard let pair = value.arrayValue, pair.count == 2 else { return [] }
            let ids = pair[0].arrayValue ?? [], dates = pair[1].arrayValue ?? []
            return zip(ids, dates).compactMap { id, date in
                guard let id = id.stringValue else { return nil }
                return (id, date.stringValue.flatMap { ISO8601DateFormatter().date(from: $0) } ?? .distantPast)
            }
        }

        /// For each id: id, title, folder, when it changed, and its text.
        static func details(_ ids: [String]) -> String {
            let list = ids.map(AppleScriptLiteral.string).joined(separator: ", ")
            return """
            on run
            	tell application "Notes"
            		set out to {}
            		repeat with theID in {\(list)}
            			try
            				set n to note id (contents of theID)
            				set end of out to {id of n, name of n, name of container of n, modification date of n, plaintext of n}
            			end try
            		end repeat
            		return out
            	end tell
            end run
            """
        }

        static func read(_ ref: String) -> String {
            """
            on run
            	set v1 to \(AppleScriptLiteral.string(ref))
            	tell application "Notes"
            \(find("v1"))
            		return {id of n, name of n, name of container of n, modification date of n, plaintext of n}
            	end tell
            end run
            """
        }

        /// A new note with `html` as its body: in `folder` (made if missing), else in the default folder.
        static func create(_ html: String, folder: String?) -> String {
            let place: String
            if let folder {
                place = """
                		set v2 to \(AppleScriptLiteral.string(folder))
                		set places to (folders whose name is v2)
                		if (count of places) is 0 then
                			set place to make new folder at (default account) with properties {name:v2}
                		else
                			set place to item 1 of places
                		end if
                """
            } else {
                place = "\t\tset place to default folder of default account"
            }
            return """
            on run
            	set v1 to \(AppleScriptLiteral.string(html))
            	tell application "Notes"
            \(place)
            		set n to make new note at place with properties {body:v1}
            		return {id of n, name of n, name of container of n}
            	end tell
            end run
            """
        }

        /// `html` added to the end of a note: not a locked one, nor one with pictures or files.
        static func append(_ html: String, to ref: String) -> String {
            """
            on run
            	set v1 to \(AppleScriptLiteral.string(ref))
            	set v2 to \(AppleScriptLiteral.string(html))
            	tell application "Notes"
            \(find("v1"))
            		if password protected of n then error "Locked" number \(Failure.locked.rawValue)
            		if (count of attachments of n) > 0 then error "Attachments" number \(Failure.attachments.rawValue)
            		set body of n to (body of n) & v2
            		return {id of n, name of n, name of container of n}
            	end tell
            end run
            """
        }

        /// A note from its fields, its text cut to `textLimit`.
        static func note(from value: JSONValue, textLimit: Int) -> JSONValue? {
            guard let fields = value.arrayValue, fields.count >= 5, let id = fields[0].stringValue else { return nil }
            let text = (fields[4].stringValue ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            var note: [String: JSONValue] = [
                "id": .string(id), "title": .string(fields[1].stringValue ?? ""), "folder": .string(fields[2].stringValue ?? ""),
                "text": .string(text.count > textLimit ? String(text.prefix(textLimit)) + "…" : text),
            ]
            if let modified = fields[3].stringValue { note["modified"] = .string(modified) }
            return .object(note)
        }

        static func notes(from value: JSONValue, textLimit: Int) -> [JSONValue] {
            (value.arrayValue ?? []).compactMap { entry in
                guard let fields = entry.arrayValue, fields.count >= 5, fields[2].stringValue != deleted else { return nil }
                return note(from: entry, textLimit: textLimit)
            }
        }
    }

    /// What they wrote, as the HTML Notes keeps: a bold title line, then a line each, and "- " lines as a list.
    enum HTML {
        static func body(_ text: String, title: String?) -> String {
            var out = title.map { "<div><b>\(escape($0))</b></div>" } ?? ""
            var list: [String] = []
            func flush() {
                guard !list.isEmpty else { return }
                out += "<ul>" + list.map { "<li>\(escape($0))</li>" }.joined() + "</ul>"
                list = []
            }
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            for raw in lines {
                let line = String(raw)
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if let item = ["- ", "• ", "* "].first(where: trimmed.hasPrefix).map({ String(trimmed.dropFirst($0.count)) }) {
                    list.append(item)
                    continue
                }
                flush()
                out += trimmed.isEmpty ? "<div><br></div>" : "<div>\(escape(line))</div>"
            }
            flush()
            return out
        }

        static func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
    }
}

/// Starting an app Hench works through without showing it: hidden, not in front, not in Recents.
enum HiddenApp {
    static func ensureRunning(_ bundleID: String, name: String) async throws {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw HostError(.notFound, "\(name) isn't on this Mac")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        for _ in 0..<40 where !app.isFinishedLaunching { try? await Task.sleep(nanoseconds: 250_000_000) }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
