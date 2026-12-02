import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// What arc-cua does through accessibility before it posts events: AppKit honours Command key equivalents
/// only in the front app, so a background chord runs the menu item that has it, and select all sets the
/// selection directly.
enum AccessibilityShortcuts {
    /// Selects all text in the app's focused element, without Command-A.
    static func selectAll(pid: pid_t) -> Bool {
        guard let field = LiveWindowDirectory.app(pid).element(kAXFocusedUIElementAttribute) else { return false }
        let length = field.string(kAXValueAttribute)?.utf16.count ?? 0
        guard let range = AXElement.axValue(CFRange(location: 0, length: length)) else { return false }
        return (try? field.set(kAXSelectedTextRangeAttribute, to: range)) != nil
    }

    /// Presses the enabled menu item whose shortcut is this Command chord. False when the chord has no
    /// Command, or no enabled item has it.
    static func menuShortcut(pid: pid_t, chord: KeyChord) -> Bool {
        guard chord.modifiers.contains(.command), let character = chord.menuCharacter,
              let bar = LiveWindowDirectory.app(pid).element(kAXMenuBarAttribute) else { return false }
        guard let item = find(in: bar, character: character, mask: chord.modifiers.menuModifierMask, depth: 0) else { return false }
        return (try? item.perform(kAXPressAction)) != nil
    }

    static let menuAttributes = ["AXMenuItemCmdChar", "AXMenuItemCmdModifiers", kAXEnabledAttribute, kAXChildrenAttribute]

    /// Depth 4 reaches the items of the menu bar's menus, as arc-cua's search does.
    private static func find(in element: AXElement, character: String, mask: Int, depth: Int) -> AXElement? {
        let values = element.values(menuAttributes)
        if let shortcut = AXElement.string(values["AXMenuItemCmdChar"]), shortcut.caseInsensitiveCompare(character) == .orderedSame,
           (values["AXMenuItemCmdModifiers"] as? NSNumber)?.intValue == mask, AXElement.bool(values[kAXEnabledAttribute]) == true {
            return element
        }
        guard depth < 4 else { return nil }
        for child in AXElement.elements(values[kAXChildrenAttribute]) {
            if let hit = find(in: child, character: character, mask: mask, depth: depth + 1) { return hit }
        }
        return nil
    }

    /// Scrolls the scroll area under a global point by `dx`, `dy` points (positive `dy` shows what is above) by
    /// setting its scroll bars. False when there is none to set.
    static func scrollByBars(pid: pid_t, at point: Point, dx: Double, dy: Double) -> Bool {
        var element = LiveWindowDirectory.app(pid).element(at: point)
        while let current = element, current.role != kAXScrollAreaRole { element = current.parent }
        guard let area = element, let frame = area.frame else { return false }
        let content = area.children.compactMap(\.frame)
        guard !content.isEmpty else { return false }
        var moved = false
        let axes: [(Double, String, Double, Double)] = [
            (dy, kAXVerticalScrollBarAttribute, frame.height, content.map(\.height).max() ?? 0),
            (dx, kAXHorizontalScrollBarAttribute, frame.width, content.map(\.width).max() ?? 0),
        ]
        for (delta, name, viewport, extent) in axes {
            guard delta != 0, extent > viewport, let bar = area.element(name), let position = bar.number(kAXValueAttribute) else { continue }
            // Scroll-bar values run 0...1 over the scrollable distance; positive deltas move up and left.
            let target = min(1, max(0, position - delta / (extent - viewport)))
            moved = (try? bar.set(kAXValueAttribute, to: NSNumber(value: target))) != nil || moved
        }
        return moved
    }

    /// A point near the top of a window where a click only focuses it: the window's frame, empty toolbar
    /// space, or the window's own title (text that belongs to the window, not to a link or button).
    static func inertPoint(pid: pid_t, bounds: Rect) -> Point? {
        let app = LiveWindowDirectory.app(pid)
        let y = bounds.y + 5
        for fraction in [0.5, 0.4, 0.6, 0.3, 0.7] {
            let point = Point(x: bounds.x + bounds.width * fraction, y: y)
            guard let element = app.element(at: point) else { continue }
            let role = element.role
            if role == kAXWindowRole || role == kAXToolbarRole { return point }
            if role == kAXStaticTextRole, element.parent?.role == kAXWindowRole { return point }
        }
        return nil
    }
}
