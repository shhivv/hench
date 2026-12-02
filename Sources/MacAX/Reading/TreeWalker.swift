import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// A sheet, dialog or popover the walk met; `isRoot` when it is the observed window itself. An anonymous sheet is
/// not an element of the snapshot (arc-cua passes it through), so its id may name no element.
struct ModalRoot {
    var element: AXElement
    var id: String
    var role: String
    var bounds: Rect?
    var isRoot: Bool
}

/// Walks what is on screen in one window (arc-cua's `_walk`): elements outside the visible area of their
/// window and scroll areas are skipped with their subtrees, lists contribute only their on-screen rows, and
/// anonymous containers are passed through. The walk stops, keeping what it has, when its source stalls.
final class TreeWalker {
    let source: NodeSource
    let identities: IdentityRegistry<AXElement>
    let maxElements: Int
    let maxDepth: Int

    private(set) var elements: [Element] = []
    private(set) var refs: [String: AXElement] = [:]
    private(set) var rowStates: [String: RowState] = [:]
    private(set) var webIDs: Set<String> = []
    private(set) var modalRoots: [ModalRoot] = []
    private(set) var listRoles = 0
    /// Window content views that came back empty: a web view whose page has just loaded.
    private(set) var emptyViews = 0
    private var visited: Set<String> = []

    init(source: NodeSource, identities: IdentityRegistry<AXElement>, maxElements: Int = 1200, maxDepth: Int = 18) {
        self.source = source
        self.identities = identities
        self.maxElements = maxElements
        self.maxDepth = maxDepth
    }

    var stoppedEarly: Bool { source.stalled }

    /// Walk from `element`. `clip` is the visible area (the window's bounds at the root).
    func walk(_ element: AXElement, parentID: String? = nil, depth: Int = 0, clip: Rect?, row: RowState? = nil, web: Bool = false) {
        guard depth <= maxDepth, elements.count < maxElements, !source.stalled else { return }
        let id = identities.id(for: element)
        guard visited.insert(id).inserted else { return }

        let attributes = source.attributes(of: element)
        guard !source.stalled else { return }
        let role = attributes.flatMap { AXCF.string($0["AXRole"]) } ?? (attributes == nil ? AXCF.string(source.attribute("AXRole", of: element)) ?? "" : "")
        let bounds = attributes.map { AXCF.bounds(position: $0["AXPosition"], size: $0["AXSize"]) }
            ?? AXCF.bounds(position: source.attribute("AXPosition", of: element), size: source.attribute("AXSize", of: element))
        let children = self.children(of: element, role: role, attributes: attributes)

        if depth == 1, children.isEmpty, fills(bounds, clip) { emptyViews += 1 }
        var clip = clip
        if let area = clip {
            if depth > 0, let bounds, !AXNames.unclippedRoles.contains(role), !TreeWalker.overlaps(bounds, area) { return }
            if depth == 0 || AXNames.clippingRoles.contains(role) { clip = TreeWalker.intersect(area, bounds) }
        }
        if AXNames.isModal(role: role, attributes: attributes) {
            modalRoots.append(ModalRoot(element: element, id: id, role: role, bounds: bounds, isRoot: depth == 0))
        }
        if AXNames.listRoles.contains(role) { listRoles += 1 }

        var built = ElementBuilder.build(element, id: id, parentID: parentID, attributes: attributes, row: row, source: source)
        if var item = built, web {
            webIDs.insert(item.id)
            if AXNames.webToggleRoles.contains(item.role), item.actions.contains(.setValue) {
                item.actions.removeAll { $0 == .setValue }
            } else if item.role == "DateTimeArea", !item.actions.contains(.setValue) {
                // Set as a whole from a date such as 2024-01-15, part by part.
                item.actions.append(.setValue)
            }
            built = item
        }
        var nextParent = parentID
        if let item = built {
            elements.append(item)
            refs[item.id] = element
            if let row { rowStates[item.id] = row }
            nextParent = item.id
        }

        var childRow = row
        if AXNames.rowRoles.contains(role) {
            // A list row carries the selection; the text and icons inside it show it.
            let selected = attributes.flatMap { AXCF.bool($0["AXSelected"]) }
            childRow = RowState(selected: selected ?? row?.selected)
        }
        let childWeb = web || role == "AXWebArea"
        for child in children {
            if elements.count >= maxElements || source.stalled { break }
            walk(child, parentID: nextParent, depth: depth + 1, clip: clip, row: childRow, web: childWeb)
        }
    }

    /// Visible rows for lists, otherwise AXChildren.
    private func children(of element: AXElement, role: String, attributes: [String: CFTypeRef]?) -> [AXElement] {
        if AXNames.listRoles.contains(role), let rows = visibleRows(of: element) {
            source.willWalk(rows: rows)
            return rows
        }
        if let attributes { return AXCF.elements(attributes["AXChildren"]) }
        return AXCF.elements(source.attribute("AXChildren", of: element))
    }

    /// A list's header and on-screen rows instead of every row it holds; nil if unknown. Columns are skipped:
    /// they contain the same cells as the rows.
    private func visibleRows(of element: AXElement) -> [AXElement]? {
        guard let values = source.values(AXNames.visibleRowAttributes, of: element) else { return nil }
        if let rows = values["AXVisibleRows"] {
            let header = AXCF.element(values["AXHeader"])
            return (header.map { [$0] } ?? []) + AXCF.elements(rows)
        }
        if let visible = values["AXVisibleChildren"] { return AXCF.elements(visible) }
        return nil
    }

    private func fills(_ bounds: Rect?, _ area: Rect?) -> Bool {
        guard let bounds, let area, area.width > 0, area.height > 0 else { return false }
        return bounds.area >= 0.5 * area.area
    }

    static func overlaps(_ bounds: Rect, _ clip: Rect) -> Bool {
        bounds.x < clip.maxX && bounds.maxX > clip.x && bounds.y < clip.maxY && bounds.maxY > clip.y
    }

    /// The visible part of `clip` inside `bounds` (empty when they do not meet), as arc narrows its clip.
    static func intersect(_ clip: Rect?, _ bounds: Rect?) -> Rect? {
        guard let clip, let bounds else { return clip ?? bounds }
        let left = max(clip.x, bounds.x), top = max(clip.y, bounds.y)
        let right = min(clip.maxX, bounds.maxX), bottom = min(clip.maxY, bounds.maxY)
        return Rect(x: left, y: top, width: max(0, right - left), height: max(0, bottom - top))
    }
}
