import EventKit
import Foundation
import HostKit

/// Which reminders to return.
public struct ReminderFilter: Codable, Hashable, Sendable {
    /// Only these lists; all when empty.
    public var listIDs: [String]
    public var includeCompleted: Bool
    public var dueFrom: Date?
    public var dueTo: Date?
    public var titleContains: String?
    public var limit: Int

    public init(listIDs: [String] = [], includeCompleted: Bool = false, dueFrom: Date? = nil, dueTo: Date? = nil, titleContains: String? = nil,
                limit: Int = 200) {
        self.listIDs = listIDs; self.includeCompleted = includeCompleted; self.dueFrom = dueFrom; self.dueTo = dueTo
        self.titleContains = titleContains; self.limit = limit
    }
}

/// A reminder as tools return it; empty fields are left out of the JSON.
public struct ReminderInfo: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var completed: Bool
    /// A local ISO 8601 time, or a day (yyyy-MM-dd) when no time is set.
    public var due: String?
    /// 0 is none; 1 is highest, 9 lowest.
    public var priority: Int
    public var listID: String?
    public var list: String?
    public var notes: String?

    enum CodingKeys: String, CodingKey {
        case id, title, completed, due, priority, list, notes
        case listID = "list_id"
    }

    init(_ reminder: EKReminder) {
        id = reminder.calendarItemIdentifier
        title = reminder.title ?? ""
        completed = reminder.isCompleted
        if let components = reminder.dueDateComponents, let date = Calendar.current.date(from: components) {
            due = components.hour == nil ? ISOTime.day(date) : ISOTime.local(date)
        }
        priority = reminder.priority
        listID = reminder.calendar?.calendarIdentifier
        list = reminder.calendar?.title
        notes = reminder.notes.flatMap { $0.isEmpty ? nil : String($0.prefix(500)) }
    }
}

/// A new reminder.
public struct ReminderDraft: Codable, Hashable, Sendable {
    public var title: String
    public var notes: String?
    public var due: Date?
    /// The due date is a day, with no time.
    public var dueIsDay: Bool
    /// The list to add it to; the user's default list when nil.
    public var listID: String?
    public var priority: Int

    public init(title: String, notes: String? = nil, due: Date? = nil, dueIsDay: Bool = false, listID: String? = nil, priority: Int = 0) {
        self.title = title; self.notes = notes; self.due = due; self.dueIsDay = dueIsDay; self.listID = listID; self.priority = priority
    }
}

/// Reminders through EventKit, with the same rules as `CalendarStore`: no prompts except `requestAccess`, and
/// created reminders recorded with a `.removeCalendarItem` undo, kept by default.
public final class RemindersStore: @unchecked Sendable {
    let kit: EventKitStore

    public init() { kit = .shared }

    /// The host's access to reminders, without asking.
    public static var authorization: PIMAuthorization { PIMAuthorization(EKEventStore.authorizationStatus(for: .reminder)) }

    /// Asks the user for full access to reminders (a system prompt) and returns the result.
    public func requestAccess() async throws -> PIMAuthorization {
        try PIMAuthorization.requireUsageDescription("NSRemindersFullAccessUsageDescription")
        _ = try await kit.store.requestFullAccessToReminders()
        return Self.authorization
    }

    /// Every reminders list.
    public func lists() throws -> [CalendarInfo] {
        try Self.authorization.requireRead("reminders")
        return kit.with { store in
            let defaultID = store.defaultCalendarForNewReminders()?.calendarIdentifier
            return store.calendars(for: .reminder).map { CalendarInfo($0, defaultID: defaultID) }
        }
    }

    /// Reminders matching the filter, soonest due first.
    public func reminders(_ filter: ReminderFilter = ReminderFilter()) async throws -> [ReminderInfo] {
        guard filter.limit > 0 else { throw HostError.invalidArguments("limit must be positive") }
        try Self.authorization.requireRead("reminders")
        let (store, predicate): (EKEventStore, NSPredicate) = try kit.with { store in
            let lists = try filter.listIDs.isEmpty ? nil : filter.listIDs.map { id in
                guard let list = store.calendar(withIdentifier: id) else { throw HostError.notFound("No reminders list \(id)") }
                return list
            }
            let predicate = filter.includeCompleted
                ? store.predicateForReminders(in: lists)
                : store.predicateForIncompleteReminders(withDueDateStarting: filter.dueFrom, ending: filter.dueTo, calendars: lists)
            return (store, predicate)
        }
        let found: [ReminderInfo] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: (reminders ?? []).map(ReminderInfo.init))
            }
        }
        return Array(found.filter { Self.matches($0, filter) }.sorted { ($0.due ?? "~") < ($1.due ?? "~") }.prefix(filter.limit))
    }

    /// Adds a reminder. Recorded as `.reminderCreated` with a `.removeCalendarItem` undo.
    @discardableResult
    public func createReminder(_ draft: ReminderDraft, ledger: LedgerRecorder? = nil) throws -> ReminderInfo {
        guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw HostError.invalidArguments("title must not be empty") }
        guard (0...9).contains(draft.priority) else { throw HostError.invalidArguments("priority must be 0 to 9") }
        try Self.authorization.requireWrite("reminders")
        let info: ReminderInfo = try kit.with { store in
            let reminder = EKReminder(eventStore: store)
            reminder.title = draft.title
            reminder.notes = draft.notes
            reminder.priority = draft.priority
            if let due = draft.due {
                let fields: Set<Calendar.Component> = draft.dueIsDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
                reminder.dueDateComponents = Calendar.current.dateComponents(fields, from: due)
            }
            if let listID = draft.listID {
                guard let list = store.calendar(withIdentifier: listID) else { throw HostError.notFound("No reminders list \(listID)") }
                reminder.calendar = list
            } else {
                guard let list = store.defaultCalendarForNewReminders() else { throw HostError.notFound("There is no default reminders list") }
                reminder.calendar = list
            }
            do {
                try store.save(reminder, commit: true)
            } catch {
                throw HostError(.commandFailed, "Could not save the reminder: \(error.localizedDescription)")
            }
            return ReminderInfo(reminder)
        }
        ledger?.record(LedgerEntry(
            kind: .reminderCreated, subject: ["id": .string(info.id), "title": .string(info.title)],
            undo: .removeCalendarItem(identifier: info.id), cleanupByDefault: false
        ))
        return info
    }

    /// Deletes a reminder by identifier, recorded without an undo.
    public func delete(identifier: String, ledger: LedgerRecorder? = nil) throws {
        try Self.authorization.requireRead("reminders")
        let title = try kit.remove(identifier: identifier)
        ledger?.record(LedgerEntry(
            kind: .other, subject: ["action": "calendar_item_deleted", "id": .string(identifier), "title": .string(title)],
            undo: nil, cleanupByDefault: false
        ))
    }

    static func matches(_ reminder: ReminderInfo, _ filter: ReminderFilter) -> Bool {
        if let text = filter.titleContains, !reminder.title.localizedCaseInsensitiveContains(text) { return false }
        // Incomplete reminders were already narrowed by due date in the predicate; completed ones are narrowed here.
        guard filter.includeCompleted, filter.dueFrom != nil || filter.dueTo != nil else { return true }
        guard let due = reminder.due.flatMap(ISOTime.date) else { return false }
        if let from = filter.dueFrom, due < from { return false }
        if let to = filter.dueTo, due > to { return false }
        return true
    }
}
