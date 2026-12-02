import EventKit
import Foundation
import HostKit

/// Which events to return from a date range.
public struct EventFilter: Codable, Hashable, Sendable {
    /// Only these calendars; all when empty.
    public var calendarIDs: [String]
    /// Case-insensitive substring of the title.
    public var titleContains: String?
    public var locationContains: String?
    public var limit: Int

    public init(calendarIDs: [String] = [], titleContains: String? = nil, locationContains: String? = nil, limit: Int = 200) {
        self.calendarIDs = calendarIDs; self.titleContains = titleContains; self.locationContains = locationContains; self.limit = limit
    }

    func matches(_ event: EKEvent) -> Bool {
        if let titleContains, !(event.title ?? "").localizedCaseInsensitiveContains(titleContains) { return false }
        if let locationContains, !(event.location ?? "").localizedCaseInsensitiveContains(locationContains) { return false }
        return true
    }
}

/// An event as tools return it; empty fields are left out of the JSON.
public struct EventInfo: Codable, Hashable, Sendable {
    /// The calendar item identifier: what `delete` and the `.removeCalendarItem` undo take.
    public var id: String
    public var title: String
    /// Local ISO 8601 times, or days (yyyy-MM-dd) for all-day events.
    public var start: String
    public var end: String
    public var allDay: Bool
    public var calendarID: String?
    public var calendar: String?
    public var location: String?
    /// The first 500 characters.
    public var notes: String?
    public var url: String?
    public var recurring: Bool

    enum CodingKeys: String, CodingKey {
        case id, title, start, end, calendar, location, notes, url, recurring
        case allDay = "all_day", calendarID = "calendar_id"
    }

    init(_ event: EKEvent) {
        id = event.calendarItemIdentifier
        title = event.title ?? ""
        allDay = event.isAllDay
        start = allDay ? ISOTime.day(event.startDate) : ISOTime.local(event.startDate)
        end = allDay ? ISOTime.day(event.endDate) : ISOTime.local(event.endDate)
        calendarID = event.calendar?.calendarIdentifier
        calendar = event.calendar?.title
        location = event.location.flatMap { $0.isEmpty ? nil : $0 }
        notes = event.notes.flatMap { $0.isEmpty ? nil : String($0.prefix(500)) }
        url = event.url?.absoluteString
        recurring = event.hasRecurrenceRules
    }
}

/// A new event.
public struct EventDraft: Codable, Hashable, Sendable {
    public var title: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    /// The calendar to add it to; the user's default calendar when nil.
    public var calendarID: String?
    public var location: String?
    public var notes: String?
    public var url: URL?
    /// Alerts this many minutes before the start.
    public var alertMinutesBefore: [Int]

    public init(title: String, start: Date, end: Date, allDay: Bool = false, calendarID: String? = nil, location: String? = nil,
                notes: String? = nil, url: URL? = nil, alertMinutesBefore: [Int] = []) {
        self.title = title; self.start = start; self.end = end; self.allDay = allDay; self.calendarID = calendarID
        self.location = location; self.notes = notes; self.url = url; self.alertMinutesBefore = alertMinutesBefore
    }

    func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw HostError.invalidArguments("title must not be empty") }
        guard end >= start else { throw HostError.invalidArguments("end must not be before start") }
        guard alertMinutesBefore.allSatisfy({ $0 >= 0 }) else { throw HostError.invalidArguments("alerts must be before the start") }
    }
}
