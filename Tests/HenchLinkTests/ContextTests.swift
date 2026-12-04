import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

final class ContextTests: XCTestCase {
    var directory: URL!
    static let utc = TimeZone(identifier: "UTC")!
    /// Fri 4 Dec 2026, 10:00 UTC.
    let now = Date(timeIntervalSince1970: 1_796_378_400)

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("context-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.utc
        return calendar
    }

    func at(_ hours: Double) -> Date { now.addingTimeInterval(hours * 3600) }

    func event(_ ref: String, _ title: String, _ start: Double, _ end: Double, details: [String: String] = [:]) -> ContextObservation {
        ContextObservation(ref: ref, kind: .event, title: title, details: details, start: at(start), end: at(end))
    }

    func week(from now: Date) -> ContextScope {
        ContextScope(kinds: [.event], during: now.addingTimeInterval(-7 * 86_400)...now.addingTimeInterval(30 * 86_400))
    }

    func testReconcilingAddsChangesAndMarksWhatTheSourceNoLongerHas() {
        let store = ContextStore(directory: directory)
        let first = store.reconcile(source: "calendar", scope: week(from: now), observed: [
            event("a", "Standup", 1, 1.5), event("b", "Dinner with Sam", 9, 11, details: ["location": "Zuni Café"]),
        ], now: now)
        XCTAssertEqual(first.map(\.what), [.added, .added])

        // Later, standup moved and dinner is cancelled; an event two months back, outside what the read covers, stays.
        let later = at(0.5)
        store.reconcile(source: "calendar", scope: ContextScope(kinds: [.event], during: at(-24 * 61)...at(-24 * 59)),
                        observed: [event("old", "Offsite", -24 * 60, -24 * 60 + 2)], now: now)
        let changes = store.reconcile(source: "calendar", scope: week(from: later), observed: [event("a", "Standup", 2, 2.5)], now: later)
        XCTAssertEqual(changes.map(\.what), [.changed, .gone])
        XCTAssertTrue(changes[0].before?.hasPrefix("starts: ") == true, changes[0].before ?? "")
        XCTAssertEqual(store.fact("calendar:b")?.status, .gone)
        XCTAssertEqual(store.fact("calendar:a")?.start, at(2))
        XCTAssertEqual(store.fact("calendar:a")?.lastConfirmed, later)
        XCTAssertEqual(store.fact("calendar:a")?.firstSeen, now, "a change keeps when it was first seen")
        XCTAssertNotEqual(store.fact("calendar:old")?.status, .gone, "outside the read's range, so not known to be gone")

        // Sam's dinner is back on.
        let back = store.reconcile(source: "calendar", scope: week(from: later), observed: [
            event("a", "Standup", 2, 2.5), event("b", "Dinner with Sam", 9, 11, details: ["location": "Zuni Café"]),
        ], now: later)
        XCTAssertEqual(back.map(\.what), [.back])
        XCTAssertEqual(store.fact("calendar:b")?.status, .current)
        XCTAssertEqual(store.changes(since: now).map(\.what), [.changed, .gone, .back])
    }

    func testTimePassingIsNotNewsAndHistoryIsDroppedInTime() {
        let store = ContextStore(directory: directory)
        store.reconcile(source: "calendar", scope: week(from: now), observed: [event("a", "Standup", 1, 1.5)], now: now)
        let afterwards = at(3)
        let changes = store.reconcile(source: "calendar", scope: week(from: afterwards), observed: [event("a", "Standup", 1, 1.5)], now: afterwards)
        XCTAssertEqual(changes, [])
        XCTAssertEqual(store.fact("calendar:a")?.status, .past)

        // Out of the read's range two months on: still past, then dropped.
        let later = now.addingTimeInterval(61 * 86_400)
        store.reconcile(source: "calendar", scope: week(from: later), observed: [], now: later)
        XCTAssertNil(store.fact("calendar:a"))
    }

    func testAQuietSourceLogsNothingButKeepsCurrent() {
        let store = ContextStore(directory: directory)
        let scope = ContextScope(kinds: [.document, .app], quiet: true)
        let report = ContextObservation(ref: "/Users/me/Documents/Q4.key", kind: .document, title: "Q4.key", start: now)
        XCTAssertEqual(store.reconcile(source: "recent", scope: scope, observed: [report], now: now), [])
        var opened = report
        opened.start = at(1)
        XCTAssertEqual(store.reconcile(source: "recent", scope: scope, observed: [opened], now: at(1)), [])
        XCTAssertEqual(store.fact("recent:/Users/me/Documents/Q4.key")?.start, at(1))
        XCTAssertEqual(store.changes(since: .distantPast), [])
    }

    func testTheStoreIsKeptOnDisk() {
        let store = ContextStore(directory: directory)
        store.reconcile(source: "reminders", scope: ContextScope(kinds: [.reminder]), observed: [
            ContextObservation(ref: "r1", kind: .reminder, title: "Pay rent", details: ["list": "Home"], start: at(5)),
        ], now: now)
        store.reconcile(source: "reminders", scope: ContextScope(kinds: [.reminder]), observed: [], now: at(1))

        let reopened = ContextStore(directory: directory)
        XCTAssertEqual(reopened.fact("reminders:r1")?.status, .gone)
        XCTAssertEqual(reopened.fact("reminders:r1")?.details["list"], "Home")
        XCTAssertEqual(reopened.changes(since: .distantPast).map(\.what), [.added, .gone])
        XCTAssertEqual(reopened.search("rent").map(\.id), ["reminders:r1"])
    }

    func testWhatsGoingOnSaysTheDayTheWeekAndWhatChanged() throws {
        let store = ContextStore(directory: directory)
        store.reconcile(source: "calendar", scope: week(from: now), observed: [
            event("standup", "Standup", -1, -0.5),
            event("lunch", "Lunch with Priya", 2, 3, details: ["location": "Tartine\n600 Guerrero St"]),
            event("flight", "Flight to NYC", 49, 55),
            event("gym", "Gym", 26, 27, details: ["recurring": "yes"]),
        ], now: now.addingTimeInterval(-7200))
        store.reconcile(source: "reminders", scope: ContextScope(kinds: [.reminder]), observed: [
            ContextObservation(ref: "r1", kind: .reminder, title: "Renew passport", start: at(-48)),
            ContextObservation(ref: "r2", kind: .reminder, title: "Call mum", details: ["due_day": "yes"], start: calendar.startOfDay(for: now)),
            ContextObservation(ref: "r3", kind: .reminder, title: "Someday: learn Rust"),
        ], now: now.addingTimeInterval(-7200))
        store.reconcile(source: "contacts", scope: ContextScope(kinds: [.person]), observed: [
            ContextObservation(ref: "p1", kind: .person, title: "Sam Lee", details: ["birthday": "1990-12-06"]),
            ContextObservation(ref: "p2", kind: .person, title: "Alex Kim", details: ["birthday": "--03-01"]),
        ], now: now.addingTimeInterval(-7200))
        let seen = now.addingTimeInterval(-3600)
        // Since they last heard: lunch moved, and a dentist appointment was added.
        store.reconcile(source: "calendar", scope: week(from: now), observed: [
            event("standup", "Standup", -1, -0.5),
            event("lunch", "Lunch with Priya", 2.5, 3.5, details: ["location": "Tartine\n600 Guerrero St"]),
            event("flight", "Flight to NYC", 49, 55), event("gym", "Gym", 26, 27, details: ["recurring": "yes"]),
            event("dentist", "Dentist", 72, 73),
        ], now: now.addingTimeInterval(-60))

        let text = try XCTUnwrap(Situation.make(facts: store.all(), changes: store.changes(since: seen), unreadable: ["Contacts"],
                                                live: Situation.Live(app: "Keynote", window: "Q4 Review.key"), now: now, calendar: calendar))
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines[0], "[What's going on, from their Mac at 10:00 (Hench keeps this current; use recall for more):")
        XCTAssertEqual(lines[1], "- On their Mac now: Keynote, “Q4 Review.key”")
        XCTAssertEqual(lines[2], "- Today: 09:00–09:30 Standup (done); 12:30–13:30 Lunch with Priya at Tartine")
        XCTAssertEqual(lines[3], "- Next 7 days: Sun 6 Dec 11:00 Flight to NYC; Mon 7 Dec 10:00 Dentist (and repeating ones)")
        XCTAssertEqual(lines[4], "- Reminders: Renew passport (overdue since Wed 2 Dec); Call mum (today); 3 open in all, 1 without a date")
        XCTAssertEqual(lines[5], "- Birthdays: Sam Lee (Sun 6 Dec, turns 36)")
        XCTAssertTrue(lines[6].hasPrefix("- Changed since the last message: changed: Lunch with Priya (Fri 4 Dec 12:30), was starts: "), lines[6])
        XCTAssertTrue(lines[6].hasSuffix("; new: Dentist (Mon 7 Dec 10:00)"), lines[6])
        XCTAssertEqual(lines.last, "- Can't see yet (not allowed on the Mac): Contacts]")

        XCTAssertNil(Situation.make(facts: [], changes: [], unreadable: [], live: nil, now: now, calendar: calendar), "nothing to say")
    }

    func testBirthdaysComeRoundEachYear() throws {
        let newYearsEve = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12)))
        let next = try XCTUnwrap(Situation.nextBirthday("--01-02", now: newYearsEve, calendar: calendar))
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: next.date), DateComponents(year: 2027, month: 1, day: 2))
        XCTAssertNil(next.age)
        XCTAssertEqual(Situation.nextBirthday("1980-12-31", now: newYearsEve, calendar: calendar)?.age, 46, "today counts")
        XCTAssertNil(Situation.nextBirthday("", now: newYearsEve, calendar: calendar))
    }

    func testRecentFilesSkipWhatIsntTheirs() {
        let home = "/Users/me"
        XCTAssertTrue(RecentUseCollector.worthKeeping("/Users/me/Documents/Taxes/2026.pdf", home: home))
        XCTAssertFalse(RecentUseCollector.worthKeeping("/Users/me/Library/Caches/x.db", home: home))
        XCTAssertFalse(RecentUseCollector.worthKeeping("/Users/me/code/app/node_modules/a/index.js", home: home))
        XCTAssertFalse(RecentUseCollector.worthKeeping("/Users/me/.zshrc", home: home))
        XCTAssertFalse(RecentUseCollector.worthKeeping("/Users/me/Hench/memory/me.md", home: home))
        XCTAssertFalse(RecentUseCollector.worthKeeping("/tmp/x.txt", home: home))
        XCTAssertEqual(RecentUseCollector.folder("/Users/me/Documents/Taxes/2026.pdf", home: home), "~/Documents/Taxes")
    }

    func testRecallFindsPeopleByWhatTheirCardSaysAndListsChanges() async throws {
        let store = ContextStore(directory: directory)
        store.reconcile(source: "contacts", scope: ContextScope(kinds: [.person]), observed: [
            ContextObservation(ref: "p1", kind: .person, title: "Priya Shah", details: ["organization": "Acme", "places": "home: Oakland, USA"]),
            ContextObservation(ref: "p2", kind: .person, title: "Shiv", details: ["me": "yes"]),
            ContextObservation(ref: "p3", kind: .person, title: "Old Friend"),
        ], now: now)
        store.reconcile(source: "contacts", scope: ContextScope(kinds: [.person]), observed: [
            ContextObservation(ref: "p1", kind: .person, title: "Priya Shah", details: ["organization": "Acme", "places": "home: Oakland, USA"]),
            ContextObservation(ref: "p2", kind: .person, title: "Shiv", details: ["me": "yes"]),
        ], now: at(1))

        let registry = OperationRegistry()
        let clock = at(2)
        RecallOperation.register(registry, store: store, now: { clock })
        let operation = try XCTUnwrap(registry.operation(named: "recall"))
        let context = OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                                       policy: PolicyEngine(config: HostConfig()) { _ in nil })
        func call(_ args: [String: JSONValue]) async throws -> JSONValue {
            try await operation.handler(Arguments(args), context).structured
        }

        let acme = try await call(["query": "acme oakland"])
        XCTAssertEqual(acme["found"], 1)
        XCTAssertEqual(acme["results"]?[0]?["title"], "Priya Shah")
        XCTAssertEqual(acme["results"]?[0]?["last_confirmed"], "1 h ago")
        let me = try await call(["query": "me", "kind": "person"])
        XCTAssertEqual(me["results"]?[0]?["title"], "Shiv", "their own card")
        let gone = try await call(["query": "old friend"])
        XCTAssertEqual(gone["found"], 0, "deleted from Contacts")
        let old = try await call(["query": "old friend", "include_old": true])
        XCTAssertEqual(old["results"]?[0]?["status"], "gone")
        XCTAssertEqual(old["results"]?[0]?["since"], "1 h ago")
        let changes = try await call(["changed_since": "90 minutes"])
        XCTAssertEqual(changes["changes"]?[0]?["what"], "gone")
        XCTAssertNil(changes["results"], "only the changes were asked for")
        do {
            _ = try await call([:])
            XCTFail("needs something to look for")
        } catch {}
    }
}
