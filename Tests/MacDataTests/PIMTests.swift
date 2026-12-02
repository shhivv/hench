import Contacts
import EventKit
import Foundation
import HostKit
import XCTest
@testable import MacData

/// Calendars, reminders and contacts without touching them: no access is requested and no user data is read.
final class PIMTests: XCTestCase {
    func testAuthorizationMapping() {
        XCTAssertEqual(PIMAuthorization(EKAuthorizationStatus.fullAccess), .fullAccess)
        XCTAssertEqual(PIMAuthorization(EKAuthorizationStatus.writeOnly), .writeOnly)
        XCTAssertEqual(PIMAuthorization(EKAuthorizationStatus.notDetermined), .notDetermined)
        XCTAssertEqual(PIMAuthorization(CNAuthorizationStatus.authorized), .fullAccess)
        XCTAssertEqual(PIMAuthorization(CNAuthorizationStatus.denied), .denied)
        XCTAssertTrue(PIMAuthorization.writeOnly.canWrite)
        XCTAssertFalse(PIMAuthorization.writeOnly.canRead)
        XCTAssertHostError(.consentRequired) { try PIMAuthorization.notDetermined.requireRead("calendars") }
        XCTAssertHostError(.permissionDenied) { try PIMAuthorization.denied.requireRead("calendars") }
        XCTAssertHostError(.permissionDenied) { try PIMAuthorization.writeOnly.requireRead("calendars") }
        XCTAssertNoThrow(try PIMAuthorization.writeOnly.requireWrite("calendars"))
    }

    func testArgumentsAreCheckedBeforeAnyStoreIsUsed() async {
        let now = Date()
        XCTAssertHostError(.invalidArguments) { try CalendarStore().createEvent(EventDraft(title: "x", start: now, end: now - 60)) }
        XCTAssertHostError(.invalidArguments) { try CalendarStore().createEvent(EventDraft(title: " ", start: now, end: now)) }
        XCTAssertHostError(.invalidArguments) { try CalendarStore().events(from: now, to: now - 1) }
        XCTAssertHostError(.invalidArguments) { try CalendarStore().events(from: now, to: now + 5 * 366 * 86400) }
        XCTAssertHostError(.invalidArguments) { try RemindersStore().createReminder(ReminderDraft(title: "x", priority: 10)) }
        await assertHostError(.invalidArguments) { try await RemindersStore().reminders(ReminderFilter(limit: 0)) }
        XCTAssertHostError(.invalidArguments) { try ContactsStore().search(ContactQuery(name: "  ")) }
    }

    func testWithoutAccessEverythingRefusesInsteadOfPrompting() async throws {
        let calendars = CalendarStore.authorization, reminders = RemindersStore.authorization, contacts = ContactsStore.authorization
        print("[pim] calendars \(calendars.rawValue), reminders \(reminders.rawValue), contacts \(contacts.rawValue)")
        if !calendars.canRead {
            XCTAssertThrowsError(try CalendarStore().calendars()) { error in
                XCTAssertTrue([.consentRequired, .permissionDenied].contains((error as? HostError)?.code), "\(error)")
            }
        }
        if !reminders.canRead {
            do {
                _ = try await RemindersStore().reminders()
                XCTFail("expected a refusal")
            } catch {
                let expected: HostError.Code = reminders == .notDetermined ? .consentRequired : .permissionDenied
                XCTAssertEqual((error as? HostError)?.code, expected, "\(error)")
            }
        }
        if !contacts.canRead {
            XCTAssertThrowsError(try ContactsStore().search(ContactQuery(name: "Appleseed"))) { error in
                XCTAssertTrue([.consentRequired, .permissionDenied].contains((error as? HostError)?.code), "\(error)")
            }
        }
        if !calendars.canRead && !reminders.canRead {
            await assertHostError(.permissionDenied) { try await DataUndo().run(.removeCalendarItem(identifier: "none")) }
        }
    }

    func testContactJSONIsCompact() {
        let contact = ContactInfo(id: "1", name: "Ada Lovelace", organization: nil, jobTitle: "Analyst", emails: ["ada@example.com"], phones: [])
        XCTAssertEqual(contact.json, ["id": "1", "name": "Ada Lovelace", "job_title": "Analyst", "emails": ["ada@example.com"]])
        XCTAssertEqual(ContactsStore.digits("+1 (555) 010-9999"), "15550109999")
    }
}
