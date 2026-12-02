import EventKit
import Foundation
import HostKit

/// Calendar events through EventKit. Every call checks authorization first and refuses instead of prompting;
/// only `requestAccess` asks the user. Created events are recorded with a `.removeCalendarItem` undo and kept by
/// default, like files a task was asked to write.
public final class CalendarStore: @unchecked Sendable {
    let kit: EventKitStore

    public init() { kit = .shared }

    /// The host's access to calendars, without asking.
    public static var authorization: PIMAuthorization { PIMAuthorization(EKEventStore.authorizationStatus(for: .event)) }

    /// Asks the user for full access to calendars (a system prompt) and returns the result.
    public func requestAccess() async throws -> PIMAuthorization {
        try PIMAuthorization.requireUsageDescription("NSCalendarsFullAccessUsageDescription")
        _ = try await kit.store.requestFullAccessToEvents()
        return Self.authorization
    }

    /// Every calendar that holds events.
    public func calendars() throws -> [CalendarInfo] {
        try Self.authorization.requireRead("calendars")
        return kit.with { store in
            let defaultID = store.defaultCalendarForNewEvents?.calendarIdentifier
            return store.calendars(for: .event).map { CalendarInfo($0, defaultID: defaultID) }
        }
    }

    /// Events overlapping a range (at most four years, EventKit's limit), soonest first.
    public func events(from start: Date, to end: Date, filter: EventFilter = EventFilter()) throws -> [EventInfo] {
        guard end > start else { throw HostError.invalidArguments("end must be after start") }
        guard end.timeIntervalSince(start) <= 4 * 366 * 86400 else { throw HostError.invalidArguments("the range must be at most four years") }
        guard filter.limit > 0 else { throw HostError.invalidArguments("limit must be positive") }
        try Self.authorization.requireRead("calendars")
        return try kit.with { store in
            var calendars: [EKCalendar]?
            if !filter.calendarIDs.isEmpty {
                calendars = try filter.calendarIDs.map { id in
                    guard let calendar = store.calendar(withIdentifier: id) else { throw HostError.notFound("No calendar \(id)") }
                    return calendar
                }
            }
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
            return store.events(matching: predicate)
                .filter(filter.matches)
                .sorted { $0.startDate < $1.startDate }
                .prefix(filter.limit)
                .map(EventInfo.init)
        }
    }

    /// Adds an event. Recorded as `.eventCreated` with a `.removeCalendarItem` undo.
    @discardableResult
    public func createEvent(_ draft: EventDraft, ledger: LedgerRecorder? = nil) throws -> EventInfo {
        try draft.validate()
        try Self.authorization.requireWrite("calendars")
        let info: EventInfo = try kit.with { store in
            let event = EKEvent(eventStore: store)
            event.title = draft.title
            event.startDate = draft.start
            event.endDate = draft.end
            event.isAllDay = draft.allDay
            event.location = draft.location
            event.notes = draft.notes
            event.url = draft.url
            event.calendar = try Self.calendar(draft.calendarID, in: store)
            for minutes in draft.alertMinutesBefore { event.addAlarm(EKAlarm(relativeOffset: TimeInterval(-60 * minutes))) }
            do {
                try store.save(event, span: .thisEvent, commit: true)
            } catch {
                throw HostError(.commandFailed, "Could not save the event: \(error.localizedDescription)")
            }
            return EventInfo(event)
        }
        ledger?.record(LedgerEntry(
            kind: .eventCreated, subject: ["id": .string(info.id), "title": .string(info.title), "start": .string(info.start)],
            undo: .removeCalendarItem(identifier: info.id), cleanupByDefault: false
        ))
        return info
    }

    /// Deletes an event (or reminder) by identifier. A deletion cannot be undone; it is recorded without one.
    public func delete(identifier: String, ledger: LedgerRecorder? = nil) throws {
        try Self.authorization.requireRead("calendars")
        let title = try kit.remove(identifier: identifier)
        ledger?.record(LedgerEntry(
            kind: .other, subject: ["action": "calendar_item_deleted", "id": .string(identifier), "title": .string(title)],
            undo: nil, cleanupByDefault: false
        ))
    }

    static func calendar(_ id: String?, in store: EKEventStore) throws -> EKCalendar {
        guard let id else {
            guard let calendar = store.defaultCalendarForNewEvents else { throw HostError.notFound("There is no default calendar") }
            return calendar
        }
        guard let calendar = store.calendar(withIdentifier: id) else { throw HostError.notFound("No calendar \(id)") }
        guard calendar.allowsContentModifications else { throw HostError.permission("The calendar \(calendar.title) is read-only") }
        return calendar
    }
}
