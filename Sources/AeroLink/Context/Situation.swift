import ApplicationServices
import Foundation

/// The "what's going on" block that comes with each message to the planner: what the person is doing on their Mac,
/// their day and week, reminders and birthdays coming up, what they've had open, and what changed in their data since
/// the last message. Built from the context store (no model involved), short enough to send every turn.
public enum Situation {
    /// What's on the screen now: the front app and its window's title (not while the screen is locked).
    public struct Live: Sendable, Equatable {
        public var app: String?
        public var window: String?

        public init(app: String? = nil, window: String? = nil) { self.app = app; self.window = window }

        /// The title of an app's focused window, through Accessibility (which Hench has); nil when it has none.
        public static func windowTitle(pid: pid_t) -> String? {
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, 0.5)
            var focused: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &focused) == .success,
                  let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
            var title: CFTypeRef?
            // swiftlint:disable:next force_cast
            guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success,
                  let text = title as? String, !text.isEmpty else { return nil }
            return String(text.prefix(120))
        }
    }

    static let mostToday = 8, mostWeek = 8, mostReminders = 6, mostBirthdays = 4, mostDocuments = 6, mostApps = 8, mostChanges = 6,
               mostTexts = 5, mostMail = 5, mostPages = 6, mostNotes = 4

    /// The block, or nil when Hench has nothing to say (no source readable, nothing on screen).
    static func make(facts: [ContextFact], changes: [ContextChange], unreadable: [String], live: Live?, now: Date,
                     calendar: Calendar = .current) -> String? {
        var lines: [String] = []
        let time = formatter("HH:mm", calendar)

        if let app = live?.app {
            lines.append("On their Mac now: \(app)" + (live?.window.map { ", “\($0)”" } ?? ""))
        }

        let events = facts.filter { $0.kind == .event && $0.status != .gone && $0.start != nil }.sorted { $0.start! < $1.start! }
        let today = events.filter { event in
            guard let start = event.start else { return false }
            if event.details["all_day"] == "yes", let end = event.end { return start <= now && now < end || calendar.isDate(start, inSameDayAs: now) }
            return calendar.isDate(start, inSameDayAs: now)
        }
        if !today.isEmpty {
            lines.append("Today: " + list(today.map { event in
                let when = event.details["all_day"] == "yes" ? "all day" : event.end.map { "\(time.string(from: event.start!))–\(time.string(from: $0))" }
                    ?? time.string(from: event.start!)
                return "\(when) \(event.title)\(place(event))" + (event.over(now) ? " (done)" : "")
            }, most: mostToday))
        }

        let startOfTomorrow = calendar.startOfDay(for: now).addingTimeInterval(86_400)
        let week = events.filter { $0.start! >= startOfTomorrow && $0.start! < startOfTomorrow.addingTimeInterval(7 * 86_400) }
        let oneOffs = week.filter { $0.details["recurring"] != "yes" }
        if !week.isEmpty {
            let day = formatter("EEE d MMM", calendar), dayTime = formatter("EEE d MMM HH:mm", calendar)
            let shown = oneOffs.isEmpty ? week : oneOffs
            lines.append("Next 7 days: " + list(shown.map { event in
                "\(event.details["all_day"] == "yes" ? day.string(from: event.start!) : dayTime.string(from: event.start!)) \(event.title)\(place(event))"
            }, most: mostWeek) + (oneOffs.isEmpty || oneOffs.count == week.count ? "" : " (and repeating ones)"))
        }

        let soon = now.addingTimeInterval(2 * 86_400)
        let reminders = facts.filter { $0.kind == .reminder && $0.status == .current }
        let due = reminders.filter { ($0.start ?? .distantFuture) <= soon }.sorted { ($0.start ?? now) < ($1.start ?? now) }
        if !due.isEmpty || !reminders.isEmpty {
            let undated = reminders.filter { $0.start == nil }.count
            var text = list(due.map { reminder in
                let start = reminder.start!
                let when = start < calendar.startOfDay(for: now) ? "overdue since \(formatter("EEE d MMM", calendar).string(from: start))"
                    : calendar.isDate(start, inSameDayAs: now) ? (reminder.details["due_day"] == "yes" ? "today" : "today \(time.string(from: start))")
                    : formatter(reminder.details["due_day"] == "yes" ? "EEE" : "EEE HH:mm", calendar).string(from: start)
                return "\(reminder.title) (\(when))"
            }, most: mostReminders)
            if text.isEmpty { text = "nothing due in the next 2 days" }
            lines.append("Reminders: \(text); \(reminders.count) open in all" + (undated > 0 ? ", \(undated) without a date" : ""))
        }

        let birthdays = facts.filter { $0.kind == .person && $0.status == .current }
            .compactMap { person in nextBirthday(person.details["birthday"], now: now, calendar: calendar).map { (person, $0) } }
            .filter { $0.1.date.timeIntervalSince(calendar.startOfDay(for: now)) < 14 * 86_400 }
            .sorted { $0.1.date < $1.1.date }
        if !birthdays.isEmpty {
            let day = formatter("EEE d MMM", calendar)
            lines.append("Birthdays: " + list(birthdays.map { person, next in
                "\(person.title) (\(calendar.isDate(next.date, inSameDayAs: now) ? "today" : day.string(from: next.date))\(next.age.map { ", turns \($0)" } ?? ""))"
            }, most: mostBirthdays))
        }

        func within(_ fact: ContextFact, _ seconds: TimeInterval) -> Bool {
            fact.status == .current && (fact.start.map { now.timeIntervalSince($0) < seconds } ?? false)
        }
        let newest: (ContextFact, ContextFact) -> Bool = { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }

        let texts = facts.filter { $0.kind == .conversation && within($0, 3 * 86_400) }.sorted(by: newest)
        if !texts.isEmpty {
            lines.append("Texts: " + list(texts.map { chat in
                let theirs = chat.details["last_from"] == "them"
                let last = lastText(chat.details["recent"])
                return "\(chat.title) (\(ContextDates.ago(chat.start!, now: now)), "
                    + (theirs ? "they wrote last" + (last.map { ": “\($0.prefix(80))”" } ?? "") : "you wrote last") + ")"
            }, most: mostTexts))
        }

        let unread = facts.filter { $0.kind == .email && $0.details["mailbox"] == "inbox" && $0.details["read"] == "no" && within($0, 3 * 86_400) }
            .sorted(by: newest)
        if !unread.isEmpty {
            lines.append("Unread mail from the last 3 days (\(unread.count)): " + list(unread.map { mail in
                "\(sender(mail.details["from"])): “\(mail.title.prefix(80))” (\(ContextDates.ago(mail.start!, now: now)))"
            }, most: mostMail))
        }

        var sites = Set<String>()
        let pages = facts.filter { $0.kind == .page && within($0, 12 * 3600) }.sorted(by: newest)
            .filter { sites.insert("\($0.details["site"] ?? "") \($0.title)").inserted }
        if !pages.isEmpty {
            lines.append("Browsing lately: " + list(pages.map { "\($0.title.prefix(70))" + ($0.details["site"].map { " (\($0))" } ?? "") }, most: mostPages))
        }

        let documents = facts.filter { $0.kind == .document && $0.status == .current }.sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }
        if !documents.isEmpty {
            lines.append("Recently opened: " + list(documents.map { "\($0.title)" + ($0.details["folder"].map { " (\($0))" } ?? "") }, most: mostDocuments))
        }
        let notes = facts.filter { $0.kind == .note && within($0, 3 * 86_400) }.sorted(by: newest)
        if !notes.isEmpty { lines.append("Notes edited lately: " + list(notes.map { String($0.title.prefix(60)) }, most: mostNotes)) }
        let apps = facts.filter { $0.kind == .app && $0.status == .current }.sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }
        if !apps.isEmpty { lines.append("Apps they've used lately: " + list(apps.map(\.title), most: mostApps)) }

        let news = changes.filter { [.event, .reminder, .person].contains($0.kind) }
        if !news.isEmpty {
            // The latest of each fact.
            var latest: [String: (order: Int, change: ContextChange)] = [:]
            for (order, change) in news.enumerated() { latest[change.id] = (order, change) }
            let dayTime = formatter("EEE d MMM HH:mm", calendar)
            let described = latest.values.sorted { $0.order < $1.order }.map(\.change).map { change -> String in
                let when = change.start.map { " (\(dayTime.string(from: $0)))" } ?? ""
                switch (change.what, change.kind) {
                case (.added, .person): return "new contact: \(change.title)"
                case (.added, _), (.back, _): return "new: \(change.title)\(change.kind == .event ? when : "")"
                case (.changed, _): return "changed: \(change.title)\(change.kind == .event ? when : "")" + (change.before.map { ", was \($0)" } ?? "")
                case (.gone, .event): return "cancelled or deleted: \(change.title)\(when)"
                case (.gone, .reminder): return "done or removed: \(change.title)"
                case (.gone, _): return "removed: \(change.title)"
                case (.past, _): return "over: \(change.title)"
                }
            }
            lines.append("Changed since the last message: " + list(described, most: mostChanges))
        }

        if !unreadable.isEmpty { lines.append("Can't see yet (not allowed on the Mac): \(unreadable.joined(separator: ", "))") }
        guard !lines.isEmpty else { return nil }
        return "[What's going on, from their Mac at \(time.string(from: now)) (Hench keeps this current; use recall for more):\n"
            + lines.map { "- \($0)" }.joined(separator: "\n") + "]"
    }

    /// The last text of a conversation's "recent" ("Them: …"), without who wrote it.
    static func lastText(_ recent: String?) -> String? {
        guard let last = recent?.components(separatedBy: " | ").last, !last.isEmpty else { return nil }
        guard let colon = last.range(of: ": ") else { return last }
        let text = String(last[colon.upperBound...])
        return text.isEmpty ? nil : text
    }

    /// "Sam Lee" from "Sam Lee <sam@example.com>"; the address when there's no name.
    static func sender(_ from: String?) -> String {
        guard let from, !from.isEmpty else { return "Someone" }
        if let open = from.range(of: " <") { return String(from[..<open.lowerBound]) }
        return from.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
    }

    static func place(_ event: ContextFact) -> String {
        guard let location = event.details["location"], !location.isEmpty else { return "" }
        return " at \(location.split(separator: "\n").first.map(String.init)?.prefix(60) ?? "")"
    }

    static func list(_ items: [String], most: Int) -> String {
        items.prefix(most).joined(separator: "; ") + (items.count > most ? "; and \(items.count - most) more" : "")
    }

    static func formatter(_ format: String, _ calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }

    /// The next birthday from "1990-04-12" or "--04-12", and the age then when the year is known.
    static func nextBirthday(_ text: String?, now: Date, calendar: Calendar) -> (date: Date, age: Int?)? {
        guard let text, !text.isEmpty else { return nil }
        let parts = text.split(separator: "-", omittingEmptySubsequences: true).compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        let (year, month, day) = parts.count == 3 ? (Optional(parts[0]), parts[1], parts[2]) : (nil, parts[0], parts[1])
        let today = calendar.startOfDay(for: now)
        let thisYear = calendar.component(.year, from: now)
        for candidate in [thisYear, thisYear + 1] {
            guard let date = calendar.date(from: DateComponents(year: candidate, month: month, day: day)), date >= today else { continue }
            return (date, year.map { candidate - $0 })
        }
        return nil
    }
}
