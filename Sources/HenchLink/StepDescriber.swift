import HenchBrowser
import Foundation
import HostKit

/// Turns the planner's Hench tool calls into steps a person reads at a glance ("Clicking “Send”", "Opening Mail"),
/// and remembers enough of each snapshot (its app, window and element names) to name what an act touches.
public struct StepDescriber: Sendable {
    public struct Step: Equatable, Sendable {
        public var title: String
        public var detail: String?
        public var app: LinkApp?
        public var windowID: UInt32?
        /// Steps with the same key in a row are shown as one ("Looking at Mail").
        public var foldKey: String?
    }

    struct SnapshotInfo: Sendable {
        var pid: Int32?
        var windowID: UInt32?
        var application: String?
        var labels: [String: String]
    }

    private var snapshots: [String: SnapshotInfo] = [:]
    private var snapshotOrder: [String] = []
    /// App names by pid, learned from results (and looked up for pids never seen).
    private var appNames: [Int32: String] = [:]
    /// Emails by id, and people's names by address, learned from email results.
    private var emails: [String: (from: String, subject: String)] = [:]
    private var emailOrder: [String] = []
    private var people: [String: String] = [:]
    /// The names of the controls on the page in Hench's browser, by ref, and the page's site, from what it last read.
    private var webLabels: [String: String] = [:]
    private var webSite: String?
    private let lookUpApp: @Sendable (Int32) -> (name: String, bundleID: String?)?

    public init(lookUpApp: @escaping @Sendable (Int32) -> (name: String, bundleID: String?)? = { _ in nil }) {
        self.lookUpApp = lookUpApp
    }

    /// Email goes through Mail's scripting, not its window: its steps show as Mail, naming people and subjects from
    /// what earlier email results said.
    func describeEmail(_ name: String, _ input: JSONValue) -> Step {
        let app = LinkApp(name: "Mail", bundleID: "com.apple.mail")
        func step(_ title: String, _ detail: String? = nil, fold: String? = nil) -> Step {
            Step(title: title, detail: detail, app: app, windowID: nil, foldKey: fold)
        }
        let to = (input["to"]?.arrayValue?.compactMap(\.stringValue) ?? input["to"]?.stringValue.map { [$0] } ?? []).map(person)
        let who = to.isEmpty ? nil : (to.count == 1 ? to[0] : "\(to[0]) and \(to.count - 1) more")
        let subject = input["subject"]?.stringValue.map { Self.trim($0, 80) }
        let message = (input["id"] ?? input["reply_to"])?.stringValue.flatMap { emails[$0] }
        switch name {
        case "email_status": return step("Checking your email", fold: "email")
        case "email_search":
            let query = input["query"]?.stringValue ?? ""
            if !query.isEmpty { return step("Searching your email for “\(Self.trim(query, 40))”", fold: "email") }
            return step(input["unread_only"]?.boolValue == true ? "Checking for new email" : "Checking your email", fold: "email")
        case "email_read":
            return step(message.map { $0.subject.isEmpty ? "Reading an email from \($0.from)" : "Reading “\(Self.trim($0.subject, 50))”" }
                        ?? "Reading an email", fold: "email")
        case "email_draft":
            if input["reply_to"] != nil { return step(message.map { "Drafting a reply to \($0.from)" } ?? "Drafting a reply", message?.subject) }
            return step(who.map { "Drafting an email to \($0)" } ?? "Drafting an email", subject)
        case "email_send": return step(who.map { "Sending to \($0)" } ?? "Sending an email", subject)
        default: return step(message.map { "Replying to \($0.from)" } ?? "Replying to an email", message?.subject)
        }
    }

    /// Gmail, through the Gmail connector on their Claude account: its steps show as Gmail, naming people and subjects
    /// from what earlier results said.
    func describeGmail(_ name: String, _ input: JSONValue) -> Step {
        let app = LinkApp(name: "Gmail")
        func step(_ title: String, _ detail: String? = nil, fold: String? = nil) -> Step {
            Step(title: title, detail: detail, app: app, windowID: nil, foldKey: fold)
        }
        let to = (input["to"]?.arrayValue?.compactMap(\.stringValue) ?? []).map(person)
        let who = to.isEmpty ? nil : (to.count == 1 ? to[0] : "\(to[0]) and \(to.count - 1) more")
        let subject = input["subject"]?.stringValue.map { Self.trim($0, 80) }
        let message = (input["messageId"] ?? input["threadId"] ?? input["replyToMessageId"])?.stringValue.flatMap { emails[$0] }
        switch name {
        case "search_threads":
            let query = input["query"]?.stringValue ?? ""
            if !query.isEmpty { return step("Searching your email for “\(Self.trim(query, 40))”", fold: "email") }
            return step("Checking your email", fold: "email")
        case "get_thread", "get_message":
            return step(message.map { $0.subject.isEmpty ? "Reading an email from \($0.from)" : "Reading “\(Self.trim($0.subject, 50))”" }
                        ?? "Reading an email", fold: "email")
        case "download_gmail_attachment": return step("Opening an attachment", message?.subject, fold: "email")
        case "create_draft", "update_draft":
            if input["replyToMessageId"] != nil { return step(message.map { "Drafting a reply to \($0.from)" } ?? "Drafting a reply", message?.subject) }
            return step(who.map { "Drafting an email to \($0)" } ?? "Drafting an email", subject)
        case "send_message": return step(who.map { "Sending to \($0)" } ?? "Sending an email", subject)
        case "reply": return step(message.map { "Replying to \($0.from)" } ?? "Replying to an email", message?.subject)
        case "forward": return step(who.map { "Forwarding to \($0)" } ?? "Forwarding an email", message?.subject)
        case "trash_message", "trash_thread": return step("Moving an email to the Trash", message?.subject)
        case "mark_message_spam", "mark_thread_spam": return step("Marking an email as spam", message?.subject)
        case "list_labels", "list_drafts", "get_draft": return step("Checking your email", fold: "email")
        default: return step("Tidying your email", message?.subject, fold: "email-labels")
        }
    }

    /// "Sam Lee" for "Sam Lee <sam@example.com>", or for an address an earlier result named; else the address.
    func person(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let open = trimmed.lastIndex(of: "<"), trimmed.hasSuffix(">") {
            let name = trimmed[..<open].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
            if !name.isEmpty { return name }
            return people[String(trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]).lowercased()] ?? trimmed
        }
        return people[trimmed.lowercased()] ?? trimmed
    }

    /// The tool's own name, without Claude Code's `mcp__hench__` prefix.
    /// A connector's tool is named for its connector too: `gmail_search_threads` for `mcp__claude_ai_Gmail__search_threads`.
    public static func bareName(_ tool: String) -> String {
        if let (connector, name) = Connectors.split(tool) { return connector.lowercased().replacingOccurrences(of: " ", with: "_") + "_" + name }
        return tool.hasPrefix("mcp__") ? String(tool.split(separator: "_", omittingEmptySubsequences: true).dropFirst(2).joined(separator: "_")) : tool
    }

    // MARK: Describing calls

    public func describe(tool: String, input: JSONValue) -> Step {
        let name = Self.bareName(tool)
        let pid = input["pid"]?.intValue.map(Int32.init)
        let snapshot = input["snapshot"]?.stringValue.flatMap { snapshots[$0] }
        let appPID = pid ?? snapshot?.pid
        let app = appPID.flatMap { self.app(pid: $0, fallback: snapshot?.application) }
        let window = input["window_id"]?.intValue.map(UInt32.init) ?? snapshot?.windowID
        let appName = app?.name ?? "the app"
        func step(_ title: String, _ detail: String? = nil, fold: String? = nil) -> Step {
            Step(title: title, detail: detail, app: app, windowID: window, foldKey: fold)
        }
        let look = appPID.map { "look:\($0)" } ?? "look"

        switch name {
        case "observe", "commands", "screenshot", "read_text", "settle", "wait":
            return step("Looking at \(appName)", fold: look)
        case "windows", "apps", "status", "host_status", "system_state":
            return step("Checking what's open on the computer", fold: "check")
        case "app_profile", "script_commands":
            return step("Learning how \(input["app"]?.stringValue ?? appName) works", fold: look)
        case "app_open":
            let target = input["app"]?.stringValue.map(Self.appDisplayName) ?? appName
            return step("Opening \(target)")
        case "app_quit": return step("Quitting \(appName)")
        case "app_hide": return step("Hiding \(appName)")
        case "app_unhide": return step("Showing \(appName)")
        case "open_url", "browser_open_tab":
            let url = input["url"]?.stringValue ?? ""
            return step("Opening \(Self.host(of: url) ?? "a page")", Self.trim(url, 80))
        case "browser_tabs": return step("Checking the browser's tabs", fold: "tabs")
        case SignInOperation.name:
            // Named for the site once the card is on their iPhone (LinkCoordinator.signInStepTitle).
            return Step(title: "Waiting for you to sign in on your iPhone", detail: input["reason"]?.stringValue.map { Self.trim($0, 80) },
                        app: nil, windowID: nil, foldKey: nil)
        case "email_status", "email_search", "email_read", "email_draft", "email_send", "email_reply":
            return describeEmail(name, input)
        case _ where Connectors.split(tool) != nil:
            let (connector, own) = Connectors.split(tool)!
            if connector == Connectors.gmail { return describeGmail(own, input) }
            return Step(title: "Using \(connector)", detail: own.replacingOccurrences(of: "_", with: " ").capitalizedFirst,
                        app: LinkApp(name: connector), windowID: nil, foldKey: nil)
        case "web_search", "WebSearch":
            let query = input["query"]?.stringValue
            return step(query.map { "Searching the web for “\(Self.trim($0, 50))”" } ?? "Searching the web", fold: "web")
        case "web_fetch", "WebFetch":
            let url = input["url"]?.stringValue ?? ""
            return step("Reading \(Self.host(of: url) ?? "a page")", Self.trim(url, 80), fold: "web")
        case "act": return describeAct(input, step: step)
        case _ where BrowserOperations.names.contains(name): return describeBrowser(name, input)
        case "run_command":
            let path: [String] = input["path"]?.arrayValue?.compactMap(\.stringValue)
                ?? input["path"]?.stringValue.map { $0.components(separatedBy: ">").map { $0.trimmingCharacters(in: .whitespaces) } } ?? []
            return step("Choosing \(path.joined(separator: " › "))")
        case "click_at": return step("Clicking in \(appName)")
        case "type_text":
            return step("Typing in \(appName)", input["text"]?.stringValue.map { Self.trim($0, 60) })
        case "press": return step("Pressing \(Self.chord(input["key"]?.stringValue ?? input["chord"]?.stringValue ?? "a key"))")
        case "scroll_at": return step("Scrolling in \(appName)")
        case "drag": return step("Dragging in \(appName)")
        case "release": return step("Finishing up in \(appName)", fold: look)
        case "file_read", "file_list", "file_stat":
            return step("Reading \(Self.fileName(input["path"]?.stringValue) ?? "files")", fold: "files")
        case "file_search":
            let query = input["name"]?.stringValue ?? input["query"]?.stringValue ?? input["content"]?.stringValue
            return step(query.map { "Searching files for “\(Self.trim($0, 40))”" } ?? "Searching files", fold: "files")
        case "file_write": return step("Saving \(Self.fileName(input["path"]?.stringValue) ?? "a file")")
        case "file_mkdir": return step("Making the folder \(Self.fileName(input["path"]?.stringValue) ?? "")")
        case CodeOperation.name:
            let names = (input["files"]?.arrayValue?.compactMap(\.stringValue) ?? []).compactMap(Self.fileName)
            return step("Working out the numbers", names.isEmpty ? nil : names.joined(separator: ", "), fold: "compute")
        case "clipboard_read": return step("Reading the clipboard")
        case "clipboard_write": return step("Copying to the clipboard")
        case "calendar_events": return step("Checking your calendar", fold: "calendar")
        case "calendar_create_event":
            return step("Adding “\(Self.trim(input["title"]?.stringValue ?? "an event", 50))” to your calendar")
        case "reminders_list": return step("Checking your reminders", fold: "reminders")
        case "reminders_create": return step("Adding the reminder “\(Self.trim(input["title"]?.stringValue ?? "", 50))”")
        case "contacts_search":
            let query = input["name"]?.stringValue ?? input["email"]?.stringValue ?? input["phone"]?.stringValue ?? ""
            return step("Looking up \(query.isEmpty ? "a contact" : "“\(Self.trim(query, 40))”") in Contacts")
        case "shortcuts_list": return step("Checking your shortcuts")
        case MessagesOperations.read:
            if let who = input["with"]?.stringValue, !who.isEmpty { return step("Reading your texts with \(Self.trim(who, 30))") }
            if let words = input["search"]?.stringValue, !words.isEmpty { return step("Searching your texts for “\(Self.trim(words, 30))”") }
            return step("Checking your texts")
        case MessagesOperations.send:
            let to = input["to"]?.stringValue.map { Self.trim($0, 30) }
            return step(to.map { "Texting \($0)" } ?? "Sending a text")
        case NotesOperations.read:
            if let words = input["search"]?.stringValue, !words.isEmpty { return step("Searching your notes for “\(Self.trim(words, 30))”") }
            if input["note"] != nil { return step("Reading a note") }
            return step("Checking your notes")
        case NotesOperations.write:
            if input["note"] != nil { return step("Adding to a note") }
            return step("Noting it down\(input["title"]?.stringValue.map { " in “\(Self.trim($0, 40))”" } ?? "")")
        case "music":
            let app = input["app"]?.stringValue ?? "your music"
            switch input["action"]?.stringValue {
            case "next": return step("Skipping to the next song")
            case "previous": return step("Going back a song")
            case "pause": return step("Pausing \(app)")
            case "play", "toggle": return step("Playing \(app)")
            case "volume": return step("Setting the volume\(input["level"]?.doubleValue.map { " to \(Int($0))" } ?? "")")
            case "song": return step("Playing a song")
            default: return step("Checking what's playing")
            }
        case RecallOperation.name:
            let query = input["query"]?.stringValue ?? ""
            return step(query.isEmpty ? "Checking what's on your Mac" : "Looking up “\(Self.trim(query, 40))”", fold: "recall")
        case FollowUpOperation.name:
            let title = Self.followUpTitle(input, now: Date())
            return Step(title: title, detail: input["about"]?.stringValue.map { Self.trim($0, 80) }, app: nil, windowID: nil, foldKey: nil)
        case MorningBriefOperation.name:
            switch input["action"]?.stringValue {
            case "on": return step("Morning brief on")
            case "off": return step("Morning brief off")
            case "set":
                let at = input["at"]?.stringValue.flatMap(MorningBriefOperation.minuteOfDay).map(MorningBriefOperation.clock)
                return step(at.map { "Morning brief at \($0)" } ?? "Morning brief moved")
            default: return step("Checking the morning brief")
            }
        case PhoneOperations.timer, PhoneOperations.alarm, PhoneOperations.location, PhoneOperations.open, "weather", "maps_search",
             "maps_directions":
            return Self.describeAway(name, input, now: Date())
        default:
            return step(name.replacingOccurrences(of: "_", with: " ").capitalizedFirst)
        }
    }

    private func describeAct(_ input: JSONValue, step: (String, String?, String?) -> Step) -> Step {
        let snapshot = input["snapshot"]?.stringValue.flatMap { snapshots[$0] }
        let element = input["element"]?.stringValue
        let label = element.flatMap { snapshot?.labels[$0] }.map { "“\(Self.trim($0, 40))”" }
        let target = label ?? "an item"
        let fold = snapshot?.pid.map { "look:\($0)" }
        switch (input["action"]?.stringValue ?? "").uppercased() {
        case "CLICK": return step("Clicking \(target)", nil, nil)
        case "DOUBLE_CLICK": return step("Opening \(target)", nil, nil)
        case "RIGHT_CLICK": return step("Opening the menu for \(target)", nil, nil)
        case "TYPE_TEXT", "SET_VALUE":
            let text = input["value"]?.stringValue.map { Self.trim($0, 60) }
            return step(label.map { "Typing in \($0)" } ?? "Typing", text, nil)
        case "PRESS_KEY": return step("Pressing \(Self.chord(input["key"]?.stringValue ?? "a key"))", nil, nil)
        case "HOTKEY": return step("Pressing \(Self.chord(input["hotkey"]?.stringValue ?? "a shortcut"))", nil, nil)
        case "SCROLL": return step("Scrolling \(label ?? "the window")", nil, fold)
        case "FOCUS": return step("Going to \(target)", nil, fold)
        case "SELECT": return step("Choosing \(target)", nil, nil)
        case "EXPAND", "COLLAPSE": return step("Opening \(target)", nil, fold)
        case "DRAG_TO", "DRAG_BY": return step("Dragging \(target)", nil, nil)
        case let action:
            return step("\(action.lowercased().replacingOccurrences(of: "_", with: " ").capitalizedFirst) \(target)", nil, nil)
        }
    }

    /// Steps in Hench's own browser: "Opening united.com", "Clicking “Book now”", "Typing in “Email”".
    func describeBrowser(_ name: String, _ input: JSONValue) -> Step {
        func step(_ title: String, _ detail: String? = nil, fold: String? = nil) -> Step {
            Step(title: title, detail: detail, app: Self.browserApp, windowID: nil, foldKey: fold)
        }
        let label = input["ref"]?.stringValue.flatMap { webLabels[$0] }.map { "“\(Self.trim($0, 40))”" }
        let page = webSite ?? "the page"
        switch name {
        case BrowserOperations.open:
            let url = input["url"]?.stringValue ?? ""
            return step("Opening \(Self.host(of: url.contains("://") ? url : "https://" + url) ?? "a page")", Self.trim(url, 80))
        case BrowserOperations.read, BrowserOperations.snapshot: return step("Looking at \(page)", fold: "browser")
        case BrowserOperations.click: return step("Clicking \(label ?? "on \(page)")")
        case BrowserOperations.type:
            let text = input["text"]?.stringValue.map { Self.trim($0, 60) }
            return step(label.map { "Typing in \($0)" } ?? "Typing on \(page)", text)
        case BrowserOperations.select:
            let option = input["option"]?.stringValue ?? input["options"]?.arrayValue?.first?.stringValue
            return step(option.map { "Choosing “\(Self.trim($0, 40))”" + (label.map { " in \($0)" } ?? "") } ?? "Choosing \(label ?? "an option")")
        case BrowserOperations.scroll: return step("Scrolling \(page)", fold: "browser")
        case BrowserOperations.back: return step("Going back")
        default: return step("Going forward")
        }
    }

    static let browserApp = LinkApp(name: BrowserOperations.appName)

    /// Steps on their iPhone, and places and the weather: no app on the Mac. "Timer set for 10 minutes", "Alarm set for
    /// 7:00 on weekdays", "Checking the weather in Chennai", "Finding coffee near you", "Directions to the airport".
    static func describeAway(_ name: String, _ input: JSONValue, now: Date, timeZone: TimeZone = .autoupdatingCurrent) -> Step {
        func step(_ title: String, _ detail: String? = nil) -> Step {
            Step(title: title, detail: detail, app: nil, windowID: nil, foldKey: nil)
        }
        let label = input["label"]?.stringValue.map { trim($0, 60) }
        let action = input["action"]?.stringValue
        let hasCoordinates = input["latitude"] != nil && input["longitude"] != nil
        switch name {
        case PhoneOperations.timer:
            switch action {
            case "list": return step("Checking your timers")
            case "cancel": return step("Timer cancelled")
            default: return step(input["seconds"]?.doubleValue.map { "Timer set for \(duration($0))" } ?? "Timer set", label)
            }
        case PhoneOperations.alarm:
            switch action {
            case "list": return step("Checking your alarms")
            case "cancel": return step("Alarm cancelled")
            default: return step(alarmTitle(input, now: now, timeZone: timeZone), label)
            }
        case PhoneOperations.location:
            return step("Checking where you are")
        case PhoneOperations.open:
            let text = input["url"]?.stringValue ?? ""
            guard let url = URL(string: text) else { return step("Opening a link on your iPhone") }
            if let shortcut = PhoneOperations.shortcut(url) {
                return step(shortcut.isEmpty ? "Running a shortcut on your iPhone" : "Running “\(trim(shortcut, 40))” on your iPhone")
            }
            let scheme = url.scheme?.lowercased()
            if scheme == "maps" || url.host?.lowercased() == "maps.apple.com" {
                let directions = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "daddr" } == true
                return step(directions ? "Opening directions in Maps" : "Opening Maps")
            }
            return step("Opening \(host(of: text) ?? "a link") on your iPhone", trim(text, 80))
        case "weather":
            if let place = input["place"]?.stringValue, !place.isEmpty { return step("Checking the weather in \(trim(place, 40))") }
            return step(hasCoordinates ? "Checking the weather where you are" : "Checking the weather")
        case "maps_search":
            let query = trim(input["query"]?.stringValue ?? "places", 40)
            if hasCoordinates { return step("Finding \(query) near you") }
            if let near = input["near"]?.stringValue, !near.isEmpty { return step("Finding \(query) near \(trim(near, 40))") }
            return step("Finding \(query)")
        default:
            let ways = ["driving": "by car", "walking": "walking", "transit": "by transit", "cycling": "by bike"]
            let way = input["mode"]?.stringValue.flatMap { ways[$0] }
            if let to = input["to"]?.stringValue, !to.isEmpty { return step("Directions to \(trim(to, 40))", way) }
            return step("Getting directions", way)
        }
    }

    /// "45 seconds", "1 minute", "10 minutes", "1 hour 30 minutes", "2 hours".
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        func unit(_ count: Int, _ name: String) -> String { "\(count) \(name)\(count == 1 ? "" : "s")" }
        if total < 60 { return unit(total, "second") }
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        if hours == 0 { return rest == 0 || minutes >= 10 ? unit(minutes, "minute") : "\(unit(minutes, "minute")) \(unit(rest, "second"))" }
        return minutes == 0 ? unit(hours, "hour") : "\(unit(hours, "hour")) \(unit(minutes, "minute"))"
    }

    /// "Alarm set for tomorrow 7:00", "Alarm set for 7:00 on weekdays", "Alarm set for 6:30 on Mon, Thu".
    static func alarmTitle(_ input: JSONValue, now: Date, timeZone: TimeZone) -> String {
        let repeats = Set(input["repeats"]?.arrayValue?.compactMap(\.intValue) ?? [])
        guard let text = input["at"]?.stringValue else { return "Alarm set" }
        let date = AlarmTime.clock(text).flatMap { clock -> Date? in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            return calendar.date(bySettingHour: clock.hour, minute: clock.minute, second: 0, of: now).map { $0 > now ? $0 : $0.addingTimeInterval(86_400) }
        } ?? FollowUpTime.absolute(text, timeZone: timeZone)
        guard let date else { return "Alarm set" }
        guard !repeats.isEmpty else { return "Alarm set for \(FollowUpTime.phrase(date, now: now, timeZone: timeZone))" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "H:mm"
        let time = formatter.string(from: date)
        let days: String
        switch repeats {
        case Set(1...7): days = "every day"
        case Set(2...6): days = "on weekdays"
        case [1, 7]: days = "on weekends"
        default: days = "on " + repeats.sorted().map { ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][$0 - 1] }.joined(separator: ", ")
        }
        return "Alarm set for \(time) \(days)"
    }

    /// "Reminder set for Friday 9:00", "Follow-up set for tomorrow 9:00", "Set for tomorrow 9:00", "Watching: the price
    /// of the headphones", "Checking follow-ups", "Reminder cancelled".
    static func followUpTitle(_ input: JSONValue, now: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        switch input["action"]?.stringValue {
        case "list": return "Checking follow-ups"
        case "cancel": return "Reminder cancelled"
        default:
            let kind = input["kind"]?.stringValue
            if kind == "watch" {
                let about = input["about"]?.stringValue.map { trim($0, 40) }
                return about.map { "Watching: \($0)" } ?? "Watching for it"
            }
            let what = kind == "check" ? "Follow-up" : kind == "task" ? "Set" : "Reminder"
            guard let at = input["at"]?.stringValue.flatMap({ FollowUpTime.parse($0, now: now, timeZone: timeZone) }) else {
                return kind == "task" ? "Set for later" : "\(what) set"
            }
            return kind == "task" ? "Set for \(FollowUpTime.phrase(at, now: now, timeZone: timeZone))"
                                  : "\(what) set for \(FollowUpTime.phrase(at, now: now, timeZone: timeZone))"
        }
    }

    // MARK: Learning from results

    /// Reads what a result says about a window (its snapshot, app, window and element names), for later steps.
    public mutating func learn(tool: String, input: JSONValue, output: JSONValue?) {
        guard let output else { return }
        if Self.bareName(tool).hasPrefix("email_") { learnEmails(output) }
        if Self.bareName(tool).hasPrefix("gmail_") { learnGmail(output) }
        if BrowserOperations.names.contains(Self.bareName(tool)) { learnPage(output) }
        var results = [output]
        if let fresh = output["snapshot_result"] ?? output["fresh"] { results.append(fresh) }
        for result in results {
            if let pid = result["pid"]?.intValue.map(Int32.init), let name = result["application"]?.stringValue, !name.isEmpty {
                appNames[pid] = name
            }
            guard let id = result["snapshot"]?.stringValue, let elements = result["elements"]?.arrayValue else { continue }
            var labels: [String: String] = [:]
            for element in elements {
                guard let elementID = element["id"]?.stringValue else { continue }
                let name = element["name"]?.stringValue ?? ""
                let value = element["value"]?.stringValue ?? ""
                let label = name.isEmpty ? value : name
                if !label.isEmpty { labels[elementID] = label }
            }
            if snapshots[id] == nil { snapshotOrder.append(id) }
            snapshots[id] = SnapshotInfo(pid: result["pid"]?.intValue.map(Int32.init), windowID: result["window_id"]?.intValue.map(UInt32.init),
                                         application: result["application"]?.stringValue, labels: labels)
            if snapshotOrder.count > 12 { snapshots[snapshotOrder.removeFirst()] = nil }
        }
    }

    /// The page's site, and its controls' names from the lines Hench's browser read (`[e12] button "Book now"`).
    private mutating func learnPage(_ output: JSONValue) {
        if let url = output["url"]?.stringValue { webSite = Self.host(of: url) }
        guard let page = output["page"]?.stringValue else { return }
        if webLabels.count > 600 { webLabels = [:] }
        for line in page.split(separator: "\n") where line.hasPrefix("[") {
            guard let close = line.firstIndex(of: "]"), let open = line.firstIndex(of: "\""),
                  let end = line[line.index(after: open)...].firstIndex(of: "\"") else { continue }
            webLabels[String(line[line.index(after: line.startIndex)..<close])] = String(line[line.index(after: open)..<end])
        }
    }

    /// Who each email is from and its subject (email_search's messages, email_read's message), and the names of the
    /// people on them, so later steps say "Reading “Lunch?”" and "Sending to Sam Lee".
    private mutating func learnEmails(_ output: JSONValue) {
        for message in output["messages"]?.arrayValue ?? [output] {
            for address in [message["from"]] + (message["to"]?.arrayValue ?? []).map(Optional.some) {
                guard let text = address?.stringValue, let open = text.lastIndex(of: "<"), text.hasSuffix(">") else { continue }
                let name = text[..<open].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
                let email = text[text.index(after: open)..<text.index(before: text.endIndex)].lowercased()
                if !name.isEmpty, people.count < 200 { people[email] = name }
            }
            guard let id = message["id"]?.stringValue else { continue }
            let from = message["from"]?.stringValue.map(person) ?? "someone"
            if emails[id] == nil { emailOrder.append(id) }
            emails[id] = (from, message["subject"]?.stringValue ?? "")
            if emailOrder.count > 100 { emails[emailOrder.removeFirst()] = nil }
        }
    }

    /// Who each Gmail thread and message is from and its subject (search_threads' threads, get_thread's messages).
    private mutating func learnGmail(_ output: JSONValue) {
        for thread in output["threads"]?.arrayValue ?? [output] {
            let messages = thread["messages"]?.arrayValue ?? []
            for (index, message) in messages.enumerated() {
                if let text = message["sender"]?.stringValue, let open = text.lastIndex(of: "<"), text.hasSuffix(">") {
                    let name = text[..<open].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
                    let email = text[text.index(after: open)..<text.index(before: text.endIndex)].lowercased()
                    if !name.isEmpty, people.count < 200 { people[email] = name }
                }
                let from = message["sender"]?.stringValue.map(person) ?? "someone"
                let about = (from, message["subject"]?.stringValue ?? "")
                var ids = [message["id"]?.stringValue]
                if index == 0 { ids.append(thread["id"]?.stringValue) }
                for id in ids.compactMap({ $0 }) {
                    if emails[id] == nil { emailOrder.append(id) }
                    emails[id] = about
                }
            }
            while emailOrder.count > 100 { emails[emailOrder.removeFirst()] = nil }
        }
    }

    /// The window a result is about, for the live view.
    public func window(of input: JSONValue, output: JSONValue?) -> (pid: Int32?, windowID: UInt32?)? {
        let snapshot = input["snapshot"]?.stringValue.flatMap { snapshots[$0] }
        let pid = output?["pid"]?.intValue.map(Int32.init) ?? input["pid"]?.intValue.map(Int32.init) ?? snapshot?.pid
        let window = output?["window_id"]?.intValue.map(UInt32.init) ?? input["window_id"]?.intValue.map(UInt32.init) ?? snapshot?.windowID
        guard pid != nil || window != nil else { return nil }
        return (pid, window)
    }

    func app(pid: Int32, fallback: String? = nil) -> LinkApp? {
        if let found = lookUpApp(pid) { return LinkApp(name: found.name, bundleID: found.bundleID, pid: pid) }
        if let name = appNames[pid] ?? fallback { return LinkApp(name: name, pid: pid) }
        return nil
    }

    // MARK: Wording

    static func trim(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }

    static func host(of url: String) -> String? {
        guard let host = URL(string: url)?.host, !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func fileName(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return (path as NSString).lastPathComponent
    }

    /// "com.apple.mail" reads as "Mail"; a name stays as it is.
    static func appDisplayName(_ app: String) -> String {
        guard app.contains("."), !app.contains(" "), let last = app.split(separator: ".").last else { return app }
        return String(last).capitalizedFirst
    }

    /// A key chord as the Mac shows it: "MOD+SHIFT+ENTER" reads "⇧⌘↩".
    static func chord(_ text: String) -> String {
        let parts = text.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        guard let key = parts.last else { return text }
        let order = ["CTRL": "⌃", "ALT": "⌥", "OPTION": "⌥", "SHIFT": "⇧", "MOD": "⌘", "CMD": "⌘", "COMMAND": "⌘"]
        let modifiers = ["CTRL", "ALT", "OPTION", "SHIFT", "MOD", "CMD", "COMMAND"].filter { parts.dropLast().contains($0) }.compactMap { order[$0] }
        let keys = ["ENTER": "↩", "RETURN": "↩", "TAB": "⇥", "ESCAPE": "⎋", "ESC": "⎋", "BACKSPACE": "⌫", "DELETE": "⌦", "SPACE": "Space",
                    "ARROW_UP": "↑", "ARROW_DOWN": "↓", "ARROW_LEFT": "←", "ARROW_RIGHT": "→", "UP": "↑", "DOWN": "↓", "LEFT": "←", "RIGHT": "→"]
        let symbol = keys[key] ?? (key.count == 1 ? key : key.capitalizedFirst)
        return Array(Set(modifiers)).sorted { "⌃⌥⇧⌘".firstIndex(of: Character($0))! < "⌃⌥⇧⌘".firstIndex(of: Character($1))! }.joined() + symbol
    }
}

extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst().lowercased()
    }
}
