import ApplicationServices
import Foundation
import HostKit
import MacSystem
@testable import MacAX

/// A synthetic accessibility tree. Elements are application elements of made-up pids: creating them sends
/// no message, and they compare and hash as real elements do.
final class FakeTree {
    private var nextPid: pid_t = 90_000
    var attributes: [AXElement: [String: CFTypeRef]] = [:]
    var actions: [AXElement: [String]] = [:]
    var settable: [AXElement: Set<String>] = [:]
    var rows: [AXElement: [String: CFTypeRef]] = [:]

    func node(
        _ role: String, title: String? = nil, value: CFTypeRef? = nil, frame: CGRect? = nil, children: [AXElement] = [],
        actions: [String] = [], settable: Set<String> = [], extra: [String: CFTypeRef] = [:]
    ) -> AXElement {
        nextPid += 1
        let element = AXElement.application(nextPid)
        var values: [String: CFTypeRef] = ["AXRole": role as CFString, "AXChildren": children.map(\.raw) as CFArray]
        if let title { values["AXTitle"] = title as CFString }
        if let value { values["AXValue"] = value }
        if let frame {
            values["AXPosition"] = AXElement.axValue(frame.origin)
            values["AXSize"] = AXElement.axValue(frame.size)
        }
        attributes[element] = values.merging(extra) { _, new in new }
        self.actions[element] = actions
        self.settable[element] = settable
        return element
    }

    func setVisibleRows(_ list: AXElement, _ visible: [AXElement]) {
        rows[list] = ["AXVisibleRows": visible.map(\.raw) as CFArray]
    }
}

/// A node source over a `FakeTree`, counting messages and able to stop answering after a number of them.
final class FakeSource: NodeSource {
    let tree: FakeTree
    var stallAfter: Int?
    private(set) var messages = 0
    private(set) var rowBatches: [[AXElement]] = []

    init(_ tree: FakeTree, stallAfter: Int? = nil) {
        self.tree = tree
        self.stallAfter = stallAfter
    }

    var stalled: Bool { stallAfter.map { messages >= $0 } ?? false }

    private func count() -> Bool {
        guard !stalled else { return false }
        messages += 1
        return true
    }

    func attributes(of element: AXElement) -> [String: CFTypeRef]? {
        count() ? tree.attributes[element] : nil
    }

    func attribute(_ name: String, of element: AXElement) -> CFTypeRef? {
        count() ? tree.attributes[element]?[name] : nil
    }

    func values(_ names: [String], of element: AXElement) -> [String: CFTypeRef]? {
        guard count() else { return nil }
        return tree.rows[element] ?? [:]
    }

    func actionNames(of element: AXElement) -> [String] {
        count() ? tree.actions[element] ?? [] : []
    }

    func isSettable(_ attribute: String, of element: AXElement) -> Bool {
        count() && (tree.settable[element]?.contains(attribute) ?? false)
    }

    func willWalk(rows: [AXElement]) { rowBatches.append(rows) }
}

/// A settle signal on a virtual clock: notifications arrive at scripted times, and waiting advances the clock
/// to the next one or to the deadline, so settle timing is tested exactly and instantly.
final class FakeSignal: SettleSignal {
    private(set) var now: Double = 0
    private var pending: [Double]
    private var value = 0
    var watchable = true

    /// `events` are times in ms, from the start of the wait.
    init(events: [Double], before: Int = 0) {
        pending = events.sorted()
        value = before
    }

    /// Notifications that arrived before the wait began.
    func arrived(_ count: Int) { value += count }

    var count: Int? { watchable ? value : nil }

    func wait(whileCountIs current: Int, untilMs deadline: Double) -> Int? {
        guard watchable else { return nil }
        if value != current { return value }
        if let next = pending.first, next <= deadline {
            pending.removeFirst()
            now = max(now, next)
            value += 1
            return value
        }
        now = max(now, deadline)
        return value
    }

    func nowMs() -> Double { now }
}
