import XCTest
@testable import MacAX

/// Settle timing on a virtual clock: event times are in ms from the start of the wait.
final class SettlerTests: XCTestCase {
    private let timing = SettleTiming(reaction: 0.6, quiet: 0.15, timeout: 2.0)

    func testNoReactionEndsAfterTheReactionWindow() {
        let signal = FakeSignal(events: [])
        let outcome = Settler.waitForQuiet(signal, before: 0, timing: timing)
        XCTAssertFalse(outcome.reacted)
        XCTAssertFalse(outcome.timedOut)
        XCTAssertEqual(outcome.elapsedMs, 600, accuracy: 0.5)
    }

    func testAReactionEndsOnceTheAppIsQuiet() {
        let signal = FakeSignal(events: [40, 90, 130])
        let outcome = Settler.waitForQuiet(signal, before: 0, timing: timing)
        XCTAssertTrue(outcome.reacted)
        XCTAssertFalse(outcome.timedOut)
        XCTAssertEqual(outcome.elapsedMs, 130 + 150, accuracy: 0.5, "quiet for 150 ms after the last notification")
        XCTAssertEqual(outcome.last, 3)
    }

    func testNotificationsBeforeTheWaitCountAsTheReaction() {
        // The app reacted between the action and the call to settle: the count already differs from `before`.
        let signal = FakeSignal(events: [], before: 5)
        let outcome = Settler.waitForQuiet(signal, before: 3, timing: timing)
        XCTAssertTrue(outcome.reacted)
        XCTAssertEqual(outcome.elapsedMs, 150, accuracy: 0.5)
    }

    func testAnAppThatNeverGoesQuietTimesOut() {
        let signal = FakeSignal(events: stride(from: 50.0, through: 3000, by: 100).map { $0 })
        let outcome = Settler.waitForQuiet(signal, before: 0, timing: timing)
        XCTAssertTrue(outcome.reacted)
        XCTAssertTrue(outcome.timedOut)
        XCTAssertEqual(outcome.elapsedMs, 2000, accuracy: 0.5)
    }

    func testUnwatchableNotificationsEndTheWaitAtOnce() {
        let signal = FakeSignal(events: [10])
        signal.watchable = false
        let outcome = Settler.waitForQuiet(signal, before: 0, timing: timing)
        XCTAssertFalse(outcome.reacted)
        XCTAssertEqual(outcome.elapsedMs, 0, accuracy: 0.5)
    }

    func testCancellationStopsTheWait() {
        let signal = FakeSignal(events: [40])
        var asked = 0
        let outcome = Settler.waitForQuiet(signal, before: 0, timing: timing, isCancelled: {
            asked += 1
            return asked > 2
        })
        XCTAssertTrue(outcome.cancelled)
        XCTAssertLessThan(outcome.elapsedMs, 600)
    }

    func testLookCountsAChangeNoNotificationAnnounced() {
        // A web checkbox changes what the page shows without a notification.
        let signal = FakeSignal(events: [])
        var looks = 0
        let outcome = Settler.waitForQuiet(signal, before: 0, timing: timing, look: {
            looks += 1
            return looks == 2
        })
        XCTAssertTrue(outcome.reacted)
        XCTAssertEqual(outcome.elapsedMs, 200 + 150, accuracy: 0.5, "seen at the second look, then quiet")
    }

    func testABusyPageHoldsOffQuietUntilItHasLoaded() {
        let signal = FakeSignal(events: [30])
        var checks = 0
        let outcome = Settler.waitForQuiet(signal, before: 0, timing: timing, busy: {
            checks += 1
            return checks < 3
        })
        XCTAssertTrue(outcome.reacted)
        XCTAssertEqual(checks, 3)
        XCTAssertGreaterThan(outcome.elapsedMs, 30 + 150 * 3 - 1)
        XCTAssertFalse(outcome.timedOut)
    }
}
