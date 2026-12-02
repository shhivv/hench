import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// The private path: subtrees read with one `AXUIElementCopyHierarchy` message each, anything else through
/// the batched source. Since a hierarchy read cannot stop at a list's visible rows, it is aimed at subtrees
/// known to be small: a window that showed no list or web area last time, or one on-screen row of a list.
final class HierarchySource: NodeSource {
    let api: HierarchyAPI
    let batched: BatchedSource
    /// Read each on-screen list row's subtree in one message.
    let prefetchRows: Bool

    private var cache: [AXElement: [String: CFTypeRef]] = [:]
    private var truncated: Set<AXElement> = []
    private(set) var hierarchyCalls = 0
    private(set) var hierarchyElements = 0
    private(set) var hierarchyFailures = 0

    init(api: HierarchyAPI, batched: BatchedSource, prefetchRows: Bool) {
        self.api = api
        self.batched = batched
        self.prefetchRows = prefetchRows
    }

    var stalled: Bool { batched.stalled }

    /// Read `root`'s whole subtree. False when the app did not answer in time (the subtree is too large or the
    /// app is busy): the walk then reads those elements one by one.
    @discardableResult
    func prefetch(_ root: AXElement) -> Bool {
        guard !stalled else { return false }
        root.setMessagingTimeout(batched.timeout)
        hierarchyCalls += 1
        switch api.read(root, attributes: AXNames.elementAttributes) {
        case .success(let result):
            hierarchyElements += result.nodes.count
            cache.merge(result.nodes) { _, new in new }
            truncated.formUnion(result.truncated)
            return !result.incomplete
        case .failure:
            hierarchyFailures += 1
            return false
        }
    }

    /// How many elements the last prefetches returned, for choosing the next window's plan.
    var cachedCount: Int { cache.count }

    func attributes(of element: AXElement) -> [String: CFTypeRef]? {
        guard var attributes = cache[element] else { return batched.attributes(of: element) }
        if truncated.contains(element), let children = batched.attribute("AXChildren", of: element) {
            attributes["AXChildren"] = children
        }
        return attributes
    }

    func attribute(_ name: String, of element: AXElement) -> CFTypeRef? {
        if let attributes = cache[element], AXNames.elementAttributes.contains(name), !(name == "AXChildren" && truncated.contains(element)) {
            return attributes[name]
        }
        return batched.attribute(name, of: element)
    }

    func values(_ names: [String], of element: AXElement) -> [String: CFTypeRef]? { batched.values(names, of: element) }
    func actionNames(of element: AXElement) -> [String] { batched.actionNames(of: element) }
    func isSettable(_ attribute: String, of element: AXElement) -> Bool { batched.isSettable(attribute, of: element) }

    func willWalk(rows: [AXElement]) {
        guard prefetchRows else { return }
        for row in rows where cache[row] == nil && !stalled {
            prefetch(row)
        }
    }
}
