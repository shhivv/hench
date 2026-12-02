import ApplicationServices
import Foundation
import HostKit
import MacSystem

extension AXApp {
    /// Snapshot context keys arc-cua's driver uses: the journal marker and the notification count read just
    /// before the walk, so a change during the walk counts as after it.
    public static let changesSeenKey = "changes_seen"
    /// The notification count read before the walk, for `settle(since:)`.
    public static let notificationsSeenKey = "notifications_seen"

    /// How long to look again at a window whose content view came back empty (a web view building its tree).
    static let emptyViewWaitMs = 600.0

    /// Read what one window shows: `windowID`, or the window `resolveWindow` picks. Only on-screen elements are
    /// read. Ids are stable for an element's lifetime in its window. With `query`, only elements whose role,
    /// name or value contains it are returned. A read the app stops answering returns what was read so far,
    /// marked `context["partial"]`.
    public func observe(windowID: UInt32? = nil, query: String? = nil) throws -> Snapshot {
        try checkRunning()
        let marker = hub.journal.sequence
        let count = hub.count
        var snapshot = try sync { try read(windowID) }
        snapshot.context[Self.changesSeenKey] = .number(Double(marker))
        if let count { snapshot.context[Self.notificationsSeenKey] = .number(Double(count)) }
        if let query, !query.isEmpty {
            snapshot.context["query"] = .string(query)
            snapshot.context["total_elements"] = .number(Double(snapshot.elements.count))
            snapshot.elements = snapshot.elements.filter { Self.matches($0, query: query) }
        }
        return snapshot
    }

    /// arc-cua's observe filter: the query in the element's role, name or value, ignoring case.
    static func matches(_ element: Element, query: String) -> Bool {
        let value = element.value.map { $0.stringValue ?? $0.jsonString() } ?? ""
        return [element.role, element.name, value].contains { $0.range(of: query, options: .caseInsensitive) != nil }
    }

    /// One observation, on the queue.
    func read(_ wanted: UInt32?) throws -> Snapshot {
        let started = HostClock.nowMs()
        let root = try self.root(wanted)
        let state = state(for: root.id)
        state.identities.beginObservation()
        let frame = root.window.values(["AXTitle", "AXPosition", "AXSize"])
        let title = AXCF.string(frame["AXTitle"]).flatMap { $0.isEmpty ? nil : $0 } ?? name
        let windowBounds = AXCF.bounds(position: frame["AXPosition"], size: frame["AXSize"])
        // Focus in another window belongs to that window's snapshot.
        var focused = root.focused
        if let window = AppWindows.owningWindow(focused.flatMap { timedElement($0.quick("AXWindow")) }, timeout: timeout),
           let id = AppWindows.identify(window, pid: pid), id != root.id {
            focused = nil
        }

        let plan = try readPlan(for: state)
        let budget = ReadBudget(seconds: limits.budget, messagingTimeout: timeout)
        state.actionNames.begin()
        var reader = WindowReader(plan: plan, api: hierarchyAPI, budget: budget, timeout: timeout, actions: state.actionNames)
        var walker = reader.walker(identities: state.identities, limits: limits)
        let emptyDeadline = HostClock.nowMs() + Self.emptyViewWaitMs
        reader.prefetch(root.window)
        walker.walk(root.window, clip: windowBounds)
        // A web view builds its tree on the first request after a page loads; until then the content view is
        // empty. Nothing announces the tree, so look again briefly.
        while walker.emptyViews > 0, !walker.stoppedEarly, HostClock.nowMs() < emptyDeadline {
            Thread.sleep(forTimeInterval: 0.05)
            state.identities.beginObservation()
            reader = WindowReader(plan: plan == .batched ? .batched : .rows, api: hierarchyAPI, budget: budget, timeout: timeout,
                                  actions: state.actionNames)
            walker = reader.walker(identities: state.identities, limits: limits)
            walker.walk(root.window, clip: windowBounds)
        }
        // Inline editors can sit outside the window's subtree.
        if let focused, !walker.stoppedEarly { walker.walk(focused, clip: windowBounds) }

        if walker.stoppedEarly {
            // What a partial read did not reach is still there: keep acting on it with the earlier references.
            state.refs.merge(walker.refs) { _, new in new }
            state.rowStates.merge(walker.rowStates) { _, new in new }
            state.webIDs.formUnion(walker.webIDs)
        } else {
            state.refs = walker.refs
            state.rowStates = walker.rowStates
            state.webIDs = walker.webIDs
        }
        state.modalRoots = walker.modalRoots
        state.plan = reader.nextPlan(state: state, shown: walker.elements.count, lists: walker.listRoles > 0 || !walker.webIDs.isEmpty,
                                     rowsForLists: readPreference == .hierarchy)
        // A partial read did not meet every element; keep what it could not check.
        if walker.stoppedEarly {
            state.identities.keepAll()
        } else if reader.hierarchy != nil {
            state.actionNames.end()
        }
        watchWebAreas(walker.elements, state: state)

        let elements = walker.elements
        var context: [String: JSONValue] = ["pid": .number(Double(pid)), "backend": "macos_ax", "window_id": .number(Double(root.id))]
        var read = reader.report
        read["ms"] = .number(HostClock.elapsedMs(since: started))
        read["messages"] = .number(Double(budget.messages))
        context["read"] = .object(read)
        if walker.stoppedEarly {
            context["partial"] = true
            context["partial_reason"] = .string(budget.stalledReason ?? "timeout")
        }
        if elements.count >= limits.maxElements { context["truncated"] = true }
        if let focused, let id = state.identities.existing(focused), walker.refs[id] != nil { context["focused"] = .string(id) }
        let modal = walker.modalRoots.map { root -> JSONValue in
            var entry: [String: JSONValue] = [
                "id": .string(root.id), "role": .string(String(root.role.dropFirst(root.role.hasPrefix("AX") ? 2 : 0))),
                "window": .bool(root.isRoot),
            ]
            if let bounds = root.bounds { entry["bounds"] = (try? JSONValue.encode(bounds.rounded)) ?? .null }
            return .object(entry)
        }
        if !modal.isEmpty { context["modal"] = .array(modal) }
        let webAreas = elements.filter { $0.role == "WebArea" }.map { JSONValue.string($0.id) }
        if !webAreas.isEmpty { context["web_areas"] = .array(webAreas) }
        if let hint = relaunchHint(elements) { context["hint"] = hint }
        log.debug("ax observe pid=\(self.pid, privacy: .public) window=\(root.id, privacy: .public) elements=\(elements.count, privacy: .public) path=\(plan.rawValue, privacy: .public)")

        return Snapshot(
            pid: pid, windowID: root.id, application: name, bundleID: bundleID, window: title,
            revision: Revision.of(elements), elements: elements, windowBounds: windowBounds, context: context
        )
    }

    /// The read path for this observation of the window, honouring the read preference.
    func readPlan(for state: WindowState) throws -> ReadPlan {
        switch readPreference {
        case .batched: return .batched
        // A window is first read batched; that read says whether it can be read whole.
        case .automatic: return hierarchyAPI == nil ? .batched : state.plan ?? .batched
        case .hierarchy:
            _ = try HierarchyAPI.load()
            return state.plan ?? .rows
        }
    }

    /// Count the notifications of a window's web pages, which they post on their web areas, not on the app.
    private func watchWebAreas(_ elements: [Element], state: WindowState) {
        for element in elements where element.role == "WebArea" && !state.watchedWebAreas.contains(element.id) {
            guard let ref = state.refs[element.id] else { continue }
            state.watchedWebAreas.insert(element.id)
            hub.watch(ref)
        }
    }
}

/// The sources of one observation, and what they did.
struct WindowReader {
    let plan: ReadPlan
    let batched: BatchedSource
    let hierarchy: HierarchySource?
    private(set) var fellBack = false

    init(plan: ReadPlan, api: HierarchyAPI?, budget: ReadBudget, timeout: Float, actions: ActionNameCache) {
        batched = BatchedSource(budget: budget, timeout: timeout)
        if plan != .batched, let api {
            self.plan = plan
            hierarchy = HierarchySource(api: api, batched: batched, prefetchRows: true, actionCache: actions)
        } else {
            self.plan = .batched
            hierarchy = nil
        }
    }

    func walker(identities: IdentityRegistry<AXElement>, limits: ReadLimits) -> TreeWalker {
        TreeWalker(source: hierarchy ?? batched, identities: identities, maxElements: limits.maxElements, maxDepth: limits.maxDepth)
    }

    /// For a whole-window plan, read the window's subtree in one message first.
    mutating func prefetch(_ window: AXElement) {
        guard plan == .whole, let hierarchy else { return }
        if !hierarchy.prefetch(window) { fellBack = true }
    }

    /// A window without lists or web areas is read whole next time. One with them, or that read far more whole
    /// than it shows, is read batched, or by rows when the preference insists on the hierarchy: a hierarchy
    /// message per row measured slower than batched reads in Finder (43 vs 39 ms for 18 rows).
    func nextPlan(state: WindowState, shown: Int, lists: Bool, rowsForLists: Bool) -> ReadPlan {
        if plan == .whole, let hierarchy, fellBack || hierarchy.hierarchyElements > max(1500, 4 * shown) { state.notWhole = true }
        if lists || state.notWhole { return rowsForLists ? .rows : .batched }
        return .whole
    }

    var report: [String: JSONValue] {
        var report: [String: JSONValue] = ["path": .string(plan == .batched ? "batched" : "hierarchy_\(plan.rawValue)")]
        if let hierarchy {
            report["hierarchy_calls"] = .number(Double(hierarchy.hierarchyCalls))
            report["cached_actions"] = .number(Double(hierarchy.actionCache?.hits ?? 0))
            report["hierarchy_elements"] = .number(Double(hierarchy.hierarchyElements))
            if hierarchy.hierarchyFailures > 0 { report["hierarchy_failures"] = .number(Double(hierarchy.hierarchyFailures)) }
            if hierarchy.hierarchyGaps > 0 { report["hierarchy_gaps"] = .number(Double(hierarchy.hierarchyGaps)) }
            if fellBack { report["fallback"] = "batched" }
        }
        return report
    }
}
