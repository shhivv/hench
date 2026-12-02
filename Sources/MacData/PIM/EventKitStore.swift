import AppKit
import EventKit
import Foundation
import HostKit

/// A calendar or reminders list.
public struct CalendarInfo: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    /// local, caldav, exchange, subscription or birthday.
    public var type: String
    public var source: String?
    /// The calendar's color as #RRGGBB.
    public var color: String?
    public var writable: Bool
    public var isDefault: Bool

    enum CodingKeys: String, CodingKey {
        case id, title, type, source, color, writable
        case isDefault = "is_default"
    }

    init(_ calendar: EKCalendar, defaultID: String?) {
        id = calendar.calendarIdentifier
        title = calendar.title
        switch calendar.type {
        case .local: type = "local"
        case .calDAV: type = "caldav"
        case .exchange: type = "exchange"
        case .subscription: type = "subscription"
        case .birthday: type = "birthday"
        @unknown default: type = "other"
        }
        source = calendar.source?.title
        color = calendar.color.usingColorSpace(.sRGB).map {
            String(format: "#%02X%02X%02X", Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255))
        }
        writable = calendar.allowsContentModifications
        isDefault = calendar.calendarIdentifier == defaultID
    }
}

/// One EventKit store for calendars, reminders and the undo executor. It is created on first use, so checking
/// authorization never connects to the calendar service, and synchronous use is serialised by a lock.
final class EventKitStore: @unchecked Sendable {
    static let shared = EventKitStore()

    private let lock = NSLock()
    private var created: EKEventStore?

    func with<T>(_ body: (EKEventStore) throws -> T) rethrows -> T {
        try lock.withLock {
            let store = created ?? EKEventStore()
            created = store
            return try body(store)
        }
    }

    var store: EKEventStore { with { $0 } }

    /// Deletes an event or reminder by its calendar item identifier. Recurring events lose this occurrence only.
    func remove(identifier: String) throws -> String {
        try with { store in
            guard let item = store.calendarItem(withIdentifier: identifier) else {
                throw HostError.notFound("No calendar item \(identifier)")
            }
            let title = item.title ?? ""
            do {
                if let event = item as? EKEvent {
                    try store.remove(event, span: .thisEvent, commit: true)
                } else if let reminder = item as? EKReminder {
                    try store.remove(reminder, commit: true)
                } else {
                    throw HostError.unsupported("\(identifier) is neither an event nor a reminder")
                }
            } catch let error as HostError {
                throw error
            } catch {
                throw HostError(.commandFailed, "Could not delete \(title): \(error.localizedDescription)")
            }
            return title
        }
    }
}

extension ISOTime {
    /// A timestamp in the user's time zone, which is how people read calendar times.
    static func local(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: false, timeZone: .current))
    }

    /// A calendar day in the user's time zone, for all-day items.
    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
