import Foundation
import HostKit
import MacSystem

/// Whether a snapshot can still be acted on.
public enum Freshness: Sendable {
    /// Nothing changed under it that matters.
    case fresh
    /// The window's structure changed since (a sheet, menu or window came or went): the structural changes,
    /// as arc-cua reports them ("AXSheetCreated AXSheet"), and the window as it is now.
    case changed([String], fresh: Snapshot)
    /// The target no longer means what it meant when observed.
    case stale(String)

    /// Whether the snapshot can be acted on as it is.
    public var isFresh: Bool { if case .fresh = self { return true }; return false }

    /// arc-cua's structural rule: after announced changes, the snapshot is changed only when the window now
    /// shows other elements; a change announced late, already in the snapshot, leaves it fresh.
    static func structural(_ snapshot: Snapshot, changes: [String], now fresh: Snapshot) -> Freshness {
        guard !changes.isEmpty, Set(fresh.elements.map(\.id)) != Set(snapshot.elements.map(\.id)) else { return .fresh }
        return .changed(changes, fresh: fresh)
    }

    /// The target rule: the element read again must still mean what it meant (its semantic guard).
    static func target(_ expected: Element, now current: Element?) -> Freshness {
        guard let current else { return .stale("\(expected.id) is no longer shown") }
        guard current.semanticGuard == expected.semanticGuard else {
            return .stale("\(expected.id) changed since it was observed: \(differences(expected, current).joined(separator: ", "))")
        }
        return .fresh
    }

    /// Which of the guarded fields differ, for the stale reason.
    static func differences(_ a: Element, _ b: Element) -> [String] {
        var fields: [String] = []
        if a.role != b.role { fields.append("role") }
        if a.name != b.name { fields.append("name") }
        if a.value != b.value { fields.append("value") }
        if a.enabled != b.enabled { fields.append("enabled") }
        if a.visible != b.visible { fields.append("visible") }
        if a.selected != b.selected { fields.append("selected") }
        if a.expanded != b.expanded { fields.append("expanded") }
        if a.parentID != b.parentID { fields.append("parent") }
        if a.source != b.source || a.metadata["url"] != b.metadata["url"] { fields.append("source") }
        return fields.isEmpty ? ["meaning"] : fields
    }
}

extension AXApp {
    /// Check a snapshot before acting on it, as arc-cua does: structural changes since it was taken are looked up
    /// in the journal, and only then is the window read again; ids that came or went make it `changed`. A change
    /// announced late, already in the snapshot, is not. With `element`, that element is read again and must still
    /// mean the same (its semantic guard). Fails with `target_unavailable` when the app or window is gone.
    public func freshness(of snapshot: Snapshot, element id: String? = nil) throws -> Freshness {
        let window = try check(snapshot, element: id)
        let marker = snapshot.context[Self.changesSeenKey]?.intValue ?? hub.journal.sequence
        let changes = hub.journal.since(marker)
        if !changes.isEmpty {
            let fresh = try observe(windowID: window, query: snapshot.context["query"]?.stringValue)
            let structural = Freshness.structural(snapshot, changes: changes.map(\.summary), now: fresh)
            if !structural.isFresh { return structural }
        }
        guard let id else { return .fresh }
        return try sync { try targetFreshness(id, in: snapshot, window: window) }
    }

    /// The snapshot's window, after checking the snapshot belongs to this app and its window still exists.
    func check(_ snapshot: Snapshot, element id: String?) throws -> UInt32 {
        try checkRunning()
        guard snapshot.pid == pid else {
            throw HostError.invalidArguments("The snapshot is of process \(snapshot.pid), not \(name) (\(pid))")
        }
        guard let window = snapshot.windowID else { throw HostError.invalidArguments("The snapshot names no window") }
        if let id, snapshot.element(id) == nil {
            throw HostError(.elementNotFound, "The snapshot has no element \(id)")
        }
        // A window closed in the background announces nothing, and its controls can still answer for a while.
        guard AppWindows.exists(window) else {
            throw HostError(.targetUnavailable,
                            "Window \(window) of process \(pid) is gone (closed, or replaced by a new one); find the app's window again.")
        }
        return window
    }

    /// Read the target again as the walk did, inside the same row, and compare what it means. On the queue.
    func targetFreshness(_ id: String, in snapshot: Snapshot, window: UInt32) throws -> Freshness {
        guard let expected = snapshot.element(id) else { throw HostError(.elementNotFound, "The snapshot has no element \(id)") }
        guard let state = windowStates[window], let ref = state.refs[id] else {
            return .stale("\(id) is no longer in the window")
        }
        let budget = ReadBudget(seconds: 2, messagingTimeout: timeout)
        let source = BatchedSource(budget: budget, timeout: timeout)
        let current = ElementBuilder.build(ref, id: id, parentID: expected.parentID, attributes: source.attributes(of: ref),
                                           row: state.rowStates[id], source: source)
        if budget.stalledReason == "timeout" { throw HostError(.timeout, "\(name) did not answer in time for \(id)") }
        return Freshness.target(expected, now: current)
    }

    /// The live accessibility element behind an id of the window's latest observation.
    public func liveElement(id: String, in windowID: UInt32) -> AXElement? {
        try? sync { windowStates[windowID]?.refs[id] }
    }

    /// The elements of a snapshot a selector picks, in reading order. A role may be given with or without "AX".
    public func resolve(_ selector: ElementSelector, in snapshot: Snapshot) -> [Element] {
        Self.resolve(selector, in: snapshot.elements)
    }

    static func resolve(_ selector: ElementSelector, in elements: [Element]) -> [Element] {
        normalised(selector).select(in: elements)
    }

    /// Snapshot roles drop "AX" (arc-cua's "Button"); `ElementSelector` adds it to the element's role but does not
    /// drop it from its own, so "AXButton" would match nothing.
    private static func normalised(_ selector: ElementSelector) -> ElementSelector {
        var copy = selector
        if let role = copy.role, role.hasPrefix("AX") { copy.role = String(role.dropFirst(2)) }
        if let within = selector.within?.selector { copy.within = ElementSelector.Box(normalised(within)) }
        return copy
    }

    /// Whether two observations of a window show something different, for a reaction no notification announced
    /// (a web checkbox): arc-cua's snapshot signature.
    public static func showsChange(from before: Snapshot, to after: Snapshot) -> Bool {
        SnapshotSignature.of(before) != SnapshotSignature.of(after)
    }
}
