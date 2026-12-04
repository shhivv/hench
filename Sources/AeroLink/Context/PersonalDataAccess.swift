import Foundation
import MacData

/// Hench's access to the person's calendars, reminders and contacts: what the context store reads, and what the
/// calendar, reminder and contact tools use. Asking shows macOS's own prompt, once each; after a refusal only System
/// Settings can change it.
public enum PersonalDataAccess {
    public enum Kind: String, CaseIterable, Sendable {
        case calendar = "Calendar", reminders = "Reminders", contacts = "Contacts"

        /// Its page in System Settings › Privacy & Security.
        public var settingsSection: String {
            switch self {
            case .calendar: "Privacy_Calendars"
            case .reminders: "Privacy_Reminders"
            case .contacts: "Privacy_Contacts"
            }
        }

        var authorization: PIMAuthorization {
            switch self {
            case .calendar: CalendarStore.authorization
            case .reminders: RemindersStore.authorization
            case .contacts: ContactsStore.authorization
            }
        }
    }

    public struct Summary: Equatable, Sendable {
        /// All three can be read.
        public var ready: Bool
        /// Not yet asked: macOS will prompt.
        public var unasked: [Kind]
        /// Refused (or calendar access to add only): System Settings is the way.
        public var refused: [Kind]
        public var line: String
    }

    public static func summary() -> Summary {
        let states = Kind.allCases.map { ($0, $0.authorization) }
        let unasked = states.filter { $0.1 == .notDetermined }.map(\.0)
        let refused = states.filter { !$0.1.canRead && $0.1 != .notDetermined }.map(\.0)
        let line: String
        if unasked.isEmpty, refused.isEmpty {
            line = "Enabled: Hench keeps up with your day and the people in it"
        } else if !refused.isEmpty {
            line = "Turn on Hench for \(list(refused)) in System Settings, under Privacy & Security"
        } else if unasked.count < Kind.allCases.count {
            line = "Allow \(list(unasked)) too, so Hench knows \(unasked.contains(.contacts) ? "who you mean" : "your day")"
        } else {
            line = "Lets Hench know your day, what's due and the people in your life"
        }
        return Summary(ready: unasked.isEmpty && refused.isEmpty, unasked: unasked, refused: refused, line: line)
    }

    /// Asks macOS for each one it hasn't asked about yet, one prompt after another.
    public static func requestUnasked() async {
        for kind in summary().unasked {
            switch kind {
            case .calendar: _ = try? await CalendarStore().requestAccess()
            case .reminders: _ = try? await RemindersStore().requestAccess()
            case .contacts: _ = try? await ContactsStore().requestAccess()
            }
        }
    }

    static func list(_ kinds: [Kind]) -> String {
        let names = kinds.map(\.rawValue)
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
