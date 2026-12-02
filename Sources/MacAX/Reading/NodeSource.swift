import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// Where a walk gets each element's data. Every accessibility message of a walk goes through one, so a walk
/// can be tested with a fake and a hung app stops it after one timed-out message.
protocol NodeSource: AnyObject {
    /// The app stopped answering (a message timed out) or the walk's time ran out: stop reading.
    var stalled: Bool { get }
    /// `AXNames.elementAttributes` of the element; nil when the app does not answer a batched read.
    func attributes(of element: AXElement) -> [String: CFTypeRef]?
    func attribute(_ name: String, of element: AXElement) -> CFTypeRef?
    func values(_ names: [String], of element: AXElement) -> [String: CFTypeRef]?
    func actionNames(of element: AXElement) -> [String]
    func isSettable(_ attribute: String, of element: AXElement) -> Bool
    /// A list's on-screen rows are about to be walked; a source may read their subtrees at once.
    func willWalk(rows: [AXElement])
}

/// Time and answers left for one walk. A message the app did not answer within the messaging timeout means
/// it is hung or busy: everything after it would wait as long, so the walk stops and keeps what it has.
final class ReadBudget {
    let deadlineMs: Double
    private(set) var stalledReason: String?
    private(set) var messages = 0

    init(seconds: Double) { deadlineMs = HostClock.nowMs() + seconds * 1000 }

    var stalled: Bool {
        if stalledReason == nil, HostClock.nowMs() > deadlineMs { stalledReason = "deadline" }
        return stalledReason != nil
    }

    /// Count one message and note a timeout.
    func record<T>(_ result: Result<T, AXFailure>) -> T? {
        messages += 1
        switch result {
        case .success(let value): return value
        case .failure(let failure):
            if failure.error == .cannotComplete, stalledReason == nil { stalledReason = "timeout" }
            return nil
        }
    }
}

/// The public path: one `AXUIElementCopyMultipleAttributeValues` message per element.
final class BatchedSource: NodeSource {
    let budget: ReadBudget
    let timeout: Float

    init(budget: ReadBudget, timeout: Float) {
        self.budget = budget
        self.timeout = timeout
    }

    var stalled: Bool { budget.stalled }

    func attributes(of element: AXElement) -> [String: CFTypeRef]? {
        values(AXNames.elementAttributes, of: element)
    }

    func values(_ names: [String], of element: AXElement) -> [String: CFTypeRef]? {
        guard !stalled else { return nil }
        element.setMessagingTimeout(timeout)
        return budget.record(element.batch(names))
    }

    func attribute(_ name: String, of element: AXElement) -> CFTypeRef? {
        guard !stalled else { return nil }
        element.setMessagingTimeout(timeout)
        return budget.record(element.attribute(name)) ?? nil
    }

    func actionNames(of element: AXElement) -> [String] {
        guard !stalled else { return [] }
        return budget.record(element.actions()) ?? []
    }

    func isSettable(_ attribute: String, of element: AXElement) -> Bool {
        guard !stalled else { return false }
        return budget.record(element.settable(attribute)) ?? false
    }

    func willWalk(rows: [AXElement]) {}
}
