import Foundation
import HostKit

/// How long to wait for an app to react and go quiet (arc-cua's SettleTiming).
public struct SettleTiming: Hashable, Sendable {
    /// Give up this soon when nothing changes.
    public var reaction: Double
    /// After a change, done once nothing more changed for this long.
    public var quiet: Double
    /// Never wait longer.
    public var timeout: Double
    /// How often `look` is asked while nothing has changed.
    public var lookEvery: Double

    /// arc-cua's defaults: 0.6 s to react, 0.15 s of quiet, 2 s at most.
    public init(reaction: Double = 0.6, quiet: Double = 0.15, timeout: Double = 2.0, lookEvery: Double = 0.1) {
        self.reaction = reaction; self.quiet = quiet; self.timeout = timeout; self.lookEvery = lookEvery
    }

    /// After moving a window or making it key, whose own notifications are not the app's reaction.
    public static let afterParking = SettleTiming(reaction: 0.1, quiet: 0.1, timeout: 0.6)
}

/// Waits for an app to finish reacting: for its notification count to move (it reacted), then to stay still
/// for `quiet` (it went quiet), within `timeout`. With no change within `reaction`, the action had no effect the
/// count can see. Unlike arc-cua's 20 ms poll, it sleeps until the next notification or the next deadline.
enum Settler {
    struct Outcome: Equatable {
        var last: Int?
        var reacted: Bool
        var timedOut: Bool
        var elapsedMs: Double
        var cancelled: Bool
    }

    /// How often cancellation is checked while nothing else wakes the wait.
    static let cancelCheckMs = 50.0
    /// How often `busy` is asked while it says busy: it is a message to the app.
    static let busyCheckMs = 100.0

    /// `before` is the count read before the action. `look`, for apps that do not announce every change, is asked
    /// every `lookEvery` while nothing has changed; true counts as a reaction. `busy` (a web page still loading)
    /// holds off "quiet" until it says false.
    static func waitForQuiet(
        _ signal: SettleSignal, before: Int, timing: SettleTiming, isCancelled: () -> Bool = { false },
        look: (() -> Bool)? = nil, busy: (() -> Bool)? = nil
    ) -> Outcome {
        let start = signal.nowMs()
        let reaction = timing.reaction * 1000, quiet = timing.quiet * 1000, timeout = timing.timeout * 1000
        let lookEvery = timing.lookEvery * 1000
        var previous = before
        var changed = false
        var quietSince = start
        var lookedAt = start
        var busyCheckedAt = -Double.infinity
        func outcome(_ timedOut: Bool, cancelled: Bool = false) -> Outcome {
            Outcome(last: previous, reacted: changed, timedOut: timedOut, elapsedMs: ((signal.nowMs() - start) * 10).rounded() / 10, cancelled: cancelled)
        }
        while true {
            if isCancelled() { return outcome(false, cancelled: true) }
            let now = signal.nowMs()
            var wake = changed ? quietSince + quiet : start + reaction
            if look != nil, !changed { wake = min(wake, lookedAt + lookEvery) }
            wake = min(wake, start + timeout, now + cancelCheckMs)
            guard let current = signal.wait(whileCountIs: previous, untilMs: wake) else { break }
            var at = signal.nowMs()
            if current != previous {
                changed = changed || current != before
                quietSince = at
            } else if let look, !changed, at - lookedAt >= lookEvery {
                lookedAt = at
                if look() {
                    changed = true
                    at = signal.nowMs()
                    quietSince = at
                }
            }
            previous = current
            let elapsed = at - start
            if changed, at - quietSince >= quiet {
                guard let busy else { break }
                if at - busyCheckedAt >= busyCheckMs {
                    busyCheckedAt = at
                    if !busy() { break }
                }
                // Still loading: it has not gone quiet yet.
                quietSince = at
            }
            if !changed, elapsed >= reaction { break }
            if elapsed >= timeout { return outcome(true) }
        }
        return outcome(false)
    }
}
