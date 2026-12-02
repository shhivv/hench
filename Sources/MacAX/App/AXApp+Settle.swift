import Foundation
import HostKit
import MacSystem

extension AXApp {
    /// Wait until the app has finished reacting, on its accessibility notifications. `before` is the count from
    /// `settleProbe()` (or a snapshot's `notifications_seen`) taken before the action, so a reaction that came before
    /// this call counts. With no reaction the wait ends after `reaction` seconds; after one, once the app was quiet
    /// for `quiet`; never after more than `timeout`. Given the snapshot acted on, a web page's unannounced changes
    /// count as a reaction, and a page still loading is not quiet.
    public func settle(
        since before: Int?, reaction: Double = 0.6, quiet: Double = 0.15, timeout: Double = 2.0, watching snapshot: Snapshot? = nil,
        isCancelled: @escaping () -> Bool = { false }
    ) -> SettleReport {
        guard let now = hub.count else { return SettleReport(reacted: false, timedOut: false, elapsedMs: 0) }
        let timing = SettleTiming(reaction: reaction, quiet: quiet, timeout: timeout)
        let outcome = Settler.waitForQuiet(hub, before: before ?? now, timing: timing, isCancelled: isCancelled,
                                           look: snapshot.flatMap(look(for:)), busy: snapshot.flatMap(busy(for:)))
        return SettleReport(reacted: outcome.reacted, timedOut: outcome.timedOut, elapsedMs: outcome.elapsedMs, cancelled: outcome.cancelled)
    }

    /// Web pages announce some changes (checkboxes, radio buttons, scrolling) to no one: while nothing is
    /// announced, look whether the window shows something else.
    private func look(for snapshot: Snapshot) -> (() -> Bool)? {
        guard let window = snapshot.windowID, snapshot.elements.contains(where: { $0.role == "WebArea" }) else { return nil }
        let signature = SnapshotSignature.of(snapshot)
        return { [self] in
            do {
                return SnapshotSignature.of(try read(window: window)) != signature
            } catch {
                return true  // The action closed the window.
            }
        }
    }

    private func read(window: UInt32) throws -> Snapshot { try sync { try read(window) } }

    /// A page is busy while its web area says so (AXElementBusy), is not yet loaded (AXLoaded), or reports loading
    /// progress short of done (AXLoadingProgress, which no notification announces). Names from AXWebConstants.h.
    private func busy(for snapshot: Snapshot) -> (() -> Bool)? {
        guard let window = snapshot.windowID else { return nil }
        let ids = snapshot.elements.filter { $0.role == "WebArea" }.map(\.id)
        guard !ids.isEmpty else { return nil }
        return { [self] in
            (try? sync {
                ids.contains { id in
                    guard let area = windowStates[window]?.refs[id] else { return false }
                    area.setMessagingTimeout(timeout)
                    let values = area.values(["AXElementBusy", "AXLoaded", "AXLoadingProgress"])
                    if AXCF.bool(values["AXElementBusy"]) == true || AXCF.bool(values["AXLoaded"]) == false { return true }
                    return AXCF.number(values["AXLoadingProgress"]).map { $0 < 1 } ?? false
                }
            }) ?? false
        }
    }

    /// Wait until the app's structure changes after `marker` (a snapshot's `changes_seen`), then until no further
    /// change came for `quiet` seconds (arc-cua's `wait`). Returns the changes since `marker`, oldest first; none
    /// after `timeout`. Fails with `cancelled` when `isCancelled` turns true.
    public func waitForStructureChange(
        since marker: Int, timeout: Double = 1.0, quiet: Double = 0.05, isCancelled: () -> Bool = { false }
    ) throws -> [String] {
        let journal = hub.journal
        let deadline = HostClock.nowMs() + timeout * 1000
        var last = marker
        while last == marker {
            if isCancelled() { throw HostError(.cancelled, "Cancelled; nothing more was done") }
            let now = HostClock.nowMs()
            if now >= deadline { return [] }
            last = journal.wait(after: marker, untilMs: min(deadline, now + Settler.cancelCheckMs))
        }
        // Then quiet, within a bound: an app that never stops changing still returns.
        let bound = deadline + 2000
        while HostClock.nowMs() < bound {
            if isCancelled() { throw HostError(.cancelled, "Cancelled; nothing more was done") }
            let latest = journal.wait(after: last, untilMs: HostClock.nowMs() + quiet * 1000)
            if latest == last { break }
            last = latest
        }
        return journal.since(marker).map(\.summary)
    }
}
