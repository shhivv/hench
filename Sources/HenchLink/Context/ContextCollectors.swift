import CoreServices
import Foundation
import MacData

/// Reads one source for the context store: everything it holds within a scope, or nil when it can't be read (not
/// allowed yet). Never asks for access: a source the person hasn't allowed is skipped until they do.
public protocol ContextCollector: Sendable {
    var source: String { get }
    func collect(now: Date) async -> (scope: ContextScope, observed: [ContextObservation])?
}

/// The person's calendars, from a week ago to a month ahead. A recurring event's occurrences share an identifier, so
/// each occurrence is its identifier and start.
public struct CalendarCollector: ContextCollector {
    public let source = "calendar"
    static let back: TimeInterval = 7 * 86_400
    static let ahead: TimeInterval = 30 * 86_400

    public init() {}

    public func collect(now: Date) async -> (scope: ContextScope, observed: [ContextObservation])? {
        guard CalendarStore.authorization.canRead else { return nil }
        let from = now.addingTimeInterval(-Self.back), to = now.addingTimeInterval(Self.ahead)
        guard let events = try? CalendarStore().events(from: from, to: to, filter: EventFilter(limit: 2000)) else { return nil }
        let observed = events.map { event in
            ContextObservation(
                ref: "\(event.id)@\(event.start)", kind: .event, title: event.title.isEmpty ? "(No title)" : event.title,
                details: ["calendar": event.calendar ?? "", "location": event.location ?? "", "url": event.url ?? "",
                          "notes": String((event.notes ?? "").prefix(300)), "all_day": event.allDay ? "yes" : "",
                          "recurring": event.recurring ? "yes" : ""],
                start: ContextDates.parse(event.start), end: ContextDates.parse(event.end)
            )
        }
        return (ContextScope(kinds: [.event], during: from...to), observed)
    }
}

/// Reminders not yet done, in every list: one completed or deleted is gone.
public struct RemindersCollector: ContextCollector {
    public let source = "reminders"

    public init() {}

    public func collect(now: Date) async -> (scope: ContextScope, observed: [ContextObservation])? {
        guard RemindersStore.authorization.canRead else { return nil }
        guard let reminders = try? await RemindersStore().reminders(ReminderFilter(includeCompleted: false, limit: 2000)) else { return nil }
        let observed = reminders.map { reminder in
            ContextObservation(
                ref: reminder.id, kind: .reminder, title: reminder.title,
                details: ["list": reminder.list ?? "", "notes": String((reminder.notes ?? "").prefix(300)),
                          "priority": reminder.priority > 0 ? (reminder.priority <= 4 ? "high" : reminder.priority == 5 ? "medium" : "low") : "",
                          "due_day": reminder.due.map { $0.count == 10 ? "yes" : "" } ?? ""],
                start: ContextDates.parse(reminder.due)
            )
        }
        return (ContextScope(kinds: [.reminder]), observed)
    }
}

/// Everyone in Contacts, and which card is the person's own.
public struct ContactsCollector: ContextCollector {
    public let source = "contacts"
    /// One store for the app's life, so Contacts tells it of changes.
    private let contacts = ContactsStore()

    public init() {}

    public func collect(now: Date) async -> (scope: ContextScope, observed: [ContextObservation])? {
        guard ContactsStore.authorization.canRead, let people = try? contacts.everyone() else { return nil }
        let observed = people.map { person in
            ContextObservation(
                ref: person.id, kind: .person, title: person.name,
                details: ["me": person.isMe ? "yes" : "", "nickname": person.nickname ?? "", "organization": person.organization ?? "",
                          "job": person.jobTitle ?? "", "emails": person.emails.joined(separator: ", "),
                          "phones": person.phones.joined(separator: ", "), "birthday": person.birthday ?? "",
                          "relations": person.relations.joined(separator: "; "), "places": person.places.joined(separator: "; ")]
            )
        }
        return (ContextScope(kinds: [.person]), observed)
    }
}

/// What the person has had open lately, from Spotlight: documents used in the last two weeks (in their home folder,
/// not in Library, hidden folders or build output) and apps used in the last month. Quiet: opening a file isn't news.
public struct RecentUseCollector: ContextCollector {
    public let source = "recent"
    static let documentDays = 14
    static let appDays = 30
    static let mostDocuments = 80
    static let skipped: Set<String> = ["Library", "node_modules", ".build", "DerivedData", "Pods", "build", "dist", ".git", "Hench"]

    public init() {}

    public func collect(now: Date) async -> (scope: ContextScope, observed: [ContextObservation])? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let documents = Self.spotlight(
            "kMDItemLastUsedDate >= $time.now(-\(Self.documentDays * 86_400)) && kMDItemContentType != \"com.apple.application-bundle\" && kMDItemContentTypeTree != \"public.folder\"",
            in: [home]
        ).filter { Self.worthKeeping($0.path, home: home) }
            .sorted { $0.used > $1.used }.prefix(Self.mostDocuments)
        let apps = Self.spotlight(
            "kMDItemContentType == \"com.apple.application-bundle\" && kMDItemLastUsedDate >= $time.now(-\(Self.appDays * 86_400))",
            in: ["/Applications", "/System/Applications", "\(home)/Applications"]
        )
        var observed = documents.map { item in
            ContextObservation(ref: item.path, kind: .document, title: item.name,
                               details: ["folder": Self.folder(item.path, home: home)], start: item.used)
        }
        observed += apps.map { item in
            ContextObservation(ref: item.path, kind: .app, title: (item.name as NSString).deletingPathExtension, start: item.used)
        }
        return (ContextScope(kinds: [.document, .app], quiet: true), observed)
    }

    static func worthKeeping(_ path: String, home: String) -> Bool {
        guard path.hasPrefix(home + "/") else { return false }
        let parts = path.dropFirst(home.count + 1).split(separator: "/")
        return !parts.dropLast().contains { $0.hasPrefix(".") || skipped.contains(String($0)) } && !(parts.last?.hasPrefix(".") ?? true)
    }

    /// "~/Documents/Taxes".
    static func folder(_ path: String, home: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        return parent.hasPrefix(home) ? "~" + parent.dropFirst(home.count) : parent
    }

    struct Found { var path: String; var name: String; var used: Date }

    /// A synchronous Spotlight query: each item's path, display name and when it was last used.
    static func spotlight(_ query: String, in scopes: [String]) -> [Found] {
        guard let mdQuery = MDQueryCreate(kCFAllocatorDefault, query as CFString,
                                          [kMDItemPath, kMDItemDisplayName, kMDItemLastUsedDate] as CFArray, nil) else { return [] }
        MDQuerySetSearchScope(mdQuery, scopes as CFArray, 0)
        guard MDQueryExecute(mdQuery, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var found: [Found] = []
        for index in 0..<MDQueryGetResultCount(mdQuery) {
            guard let raw = MDQueryGetResultAtIndex(mdQuery, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String,
                  let used = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date else { continue }
            let name = MDItemCopyAttribute(item, kMDItemDisplayName) as? String ?? (path as NSString).lastPathComponent
            found.append(Found(path: path, name: name, used: used))
        }
        return found
    }
}
