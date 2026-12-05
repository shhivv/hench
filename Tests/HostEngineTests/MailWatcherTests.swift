import Foundation
import HostKit
import MacScripting
import XCTest
@testable import HostEngine

/// New-mail watching against a stand-in for Mail, with its watermark in a temporary folder.
final class MailWatcherTests: XCTestCase {
    private var folder: URL!
    private var mail: FakeMail!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let clock = Clock()

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date()
        var now: Date {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("mail-watcher-\(UUID().uuidString)", isDirectory: true)
        mail = FakeMail()
        mail.accountList = [MailFixtures.gmail]
        clock.now = start
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func watcher(launchesMail: Bool = false) -> MailWatcher {
        let clock = clock
        return MailWatcher(mail: mail, file: folder.appendingPathComponent("mail-watcher.json"), lookback: 900, batch: 25,
                           launchesMail: launchesMail, now: { clock.now })
    }

    private func arrive(_ id: String, at offset: TimeInterval, in box: MailboxRef = MailFixtures.inbox) {
        mail.messages.append(MailFixtures.message(id, in: box, subject: id, received: start.addingTimeInterval(offset)))
    }

    func testFirstLookSetsTheWatermarkThenOnlyNewMailIsReported() async throws {
        arrive("already-there", at: -60)
        let watcher = watcher()
        let first = try await watcher.check()
        XCTAssertEqual(first, [], "mail already in the inbox isn't new")
        XCTAssertEqual(mail.searches.first?.since, start.addingTimeInterval(-900))
        XCTAssertEqual(mail.searches.first?.mailboxes, [], "every inbox")

        arrive("lunch", at: 30)
        arrive("lease", at: 90)
        arrive("sent", at: 100, in: MailFixtures.sent)
        clock.now = start.addingTimeInterval(120)
        let second = try await watcher.check()
        XCTAssertEqual(second.map(\.subject), ["lunch", "lease"], "oldest first, inboxes only")
        XCTAssertEqual(mail.searches.last?.since, start.addingTimeInterval(-900), "from before the watermark, for mail that syncs late")

        let third = try await watcher.check()
        XCTAssertEqual(third, [], "nothing twice")
        XCTAssertEqual(mail.searches.last?.since, start.addingTimeInterval(90 - 900), "the watermark moved to the newest arrival")
    }

    private func subjects(_ watcher: MailWatcher) async throws -> [String] {
        try await watcher.check().map(\.subject)
    }

    func testMailThatSyncsLateIsReportedOnceAndOldMailNever() async throws {
        let watcher = watcher()
        _ = try await watcher.check()
        arrive("new", at: 300)
        let first = try await subjects(watcher)
        XCTAssertEqual(first, ["new"])
        arrive("late", at: 200)
        arrive("ancient", at: -2000)
        let second = try await subjects(watcher)
        XCTAssertEqual(second, ["late"], "received before the watermark but not seen yet")
        let third = try await subjects(watcher)
        XCTAssertEqual(third, [])
    }

    func testTheWatermarkSurvivesARestart() async throws {
        _ = try await watcher().check()
        arrive("before restart", at: 10)
        let before = try await subjects(watcher())
        XCTAssertEqual(before, ["before restart"])
        arrive("after restart", at: 20)
        let after = try await subjects(watcher())
        XCTAssertEqual(after, ["after restart"], "a new watcher reads the saved watermark")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("mail-watcher.json").path))
    }

    func testItNeverStartsMailOrAsksWhatMailWouldRefuse() async throws {
        mail.state = MailAvailability(installed: true, running: false, control: .unknown)
        let closed = try await subjects(watcher())
        XCTAssertEqual(closed, [])
        XCTAssertEqual(mail.launches, 0)
        XCTAssertTrue(mail.searches.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("mail-watcher.json").path), "no watermark yet")

        for control in [MailAvailability.Control.refused, .notAsked] {
            mail.state = MailAvailability(installed: true, running: true, control: control)
            let refused = try await subjects(watcher())
            XCTAssertEqual(refused, [])
            XCTAssertTrue(mail.searches.isEmpty)
        }

        mail.state = MailAvailability(installed: true, running: false, control: .allowed)
        _ = try await watcher(launchesMail: true).check()
        XCTAssertEqual(mail.launches, 1, "only when told to")
        XCTAssertEqual(mail.searches.count, 1)
    }

    func testAdvanceKeepsOnlyWhatItStillNeeds() {
        let box = MailFixtures.inbox
        func envelope(_ id: String, _ offset: TimeInterval?) -> MailEnvelope {
            MailEnvelope(id: MailMessageID(mailbox: box, messageID: id), account: "Google", from: "a", subject: id,
                         date: offset.map { start.addingTimeInterval($0) }, unread: true)
        }
        let state = MailWatcher.State(watermark: start, seen: [envelope("seen", -10).id.token: start.addingTimeInterval(-10)])
        let result = MailWatcher.advance(state, with: [envelope("b", 2000), envelope("seen", -10), envelope("a", 5), envelope("a", 5),
                                                       envelope("no date", nil), envelope("too old", -901)], lookback: 900)
        XCTAssertEqual(result.new.map(\.subject), ["a", "b"])
        XCTAssertEqual(result.state.watermark, start.addingTimeInterval(2000))
        XCTAssertEqual(Set(result.state.seen.keys), [envelope("b", 0).id.token], "only what is within the lookback of the new watermark")
    }

    // MARK: The doorbell

    private func waitFor(_ what: String, seconds: Double = 5, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { return XCTFail("waited for \(what)") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func testANewUnreadCountLooksAtOnceInsteadOfWaitingForTheMinute() async throws {
        mail.unread = 3
        let watcher = self.watcher()
        await watcher.start(every: 3600, ring: 0.5) { _ in }
        try await waitFor("the first look") { mail.searches.count == 1 }
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(mail.searches.count, 1, "the same count: no search, only the cheap question")
        mail.unread = 4
        try await waitFor("a look for the new mail") { mail.searches.count == 2 }
        mail.unread = nil
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(mail.searches.count, 2, "a count Mail can't give isn't a change")
        await watcher.stop()
    }
}
