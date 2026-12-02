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
    /// Elements the hierarchy listed without attributes, read one by one instead.
    private(set) var hierarchyGaps = 0
    private var unreadEntries: Set<AXElement> = []

    /// The window's action names from earlier observations, when given.
    let actionCache: ActionNameCache?

    init(api: HierarchyAPI, batched: BatchedSource, prefetchRows: Bool, actionCache: ActionNameCache? = nil) {
        self.api = api
        self.batched = batched
        self.prefetchRows = prefetchRows
        self.actionCache = actionCache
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
        // Elements read from the cache are acted on later too: give each its timeout.
        element.setMessagingTimeout(batched.timeout)
        guard var attributes = cached(element) else { return batched.attributes(of: element) }
        if truncated.contains(element), let children = batched.attribute("AXChildren", of: element) {
            attributes["AXChildren"] = children
        }
        return attributes
    }

    func attribute(_ name: String, of element: AXElement) -> CFTypeRef? {
        if let attributes = cached(element), AXNames.elementAttributes.contains(name), !(name == "AXChildren" && truncated.contains(element)) {
            return attributes[name]
        }
        return batched.attribute(name, of: element)
    }

    /// The element's entry, when the hierarchy read it. It can list an element with no attributes at all (seen
    /// on a title-bar group that appeared after launch, which batched reads answer); such an entry is unread.
    private func cached(_ element: AXElement) -> [String: CFTypeRef]? {
        guard let attributes = cache[element] else { return nil }
        guard attributes["AXRole"] != nil else {
            if unreadEntries.insert(element).inserted { hierarchyGaps += 1 }
            return nil
        }
        return attributes
    }

    func values(_ names: [String], of element: AXElement) -> [String: CFTypeRef]? { batched.values(names, of: element) }
    func actionNames(of element: AXElement) -> [String] {
        guard let actionCache else { return batched.actionNames(of: element) }
        return actionCache.names(of: element) { batched.readActionNames(of: element) }
    }
    func isSettable(_ attribute: String, of element: AXElement) -> Bool { batched.isSettable(attribute, of: element) }

    func willWalk(rows: [AXElement]) {
        guard prefetchRows else { return }
        for row in rows where cache[row] == nil && !stalled {
            prefetch(row)
        }
    }
}
