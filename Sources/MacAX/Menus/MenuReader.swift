import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// An app's menu bar, read without opening a menu (arc-cua's macos_menus). Accessibility exposes the whole
/// bar, and pressing an item runs it while the app stays in the background. The Apple menu belongs to the
/// system and is left out of listings.
struct MenuReader {
    struct Item {
        var path: [String]
        var attributes: [String: CFTypeRef]
        var element: AXElement
    }

    static let attributes = [
        "AXRole", "AXTitle", "AXEnabled", "AXMenuItemCmdChar", "AXMenuItemCmdModifiers", "AXMenuItemMarkChar", "AXChildren",
    ]
    static let maxDepth = 6

    let app: AXElement
    let timeout: Float

    /// Each runnable item in menu order, until `visit` returns false.
    func items(includeAppleMenu: Bool, _ visit: (Item) -> Bool) throws {
        app.setMessagingTimeout(timeout)
        let bar: AXElement
        switch app.attribute("AXMenuBar") {
        case .success(let value?) where AXCF.element(value) != nil: bar = AXCF.element(value)!
        case .failure(let failure) where failure.error == .cannotComplete: throw failure.hostError
        default:
            throw HostError(.targetUnavailable, "The app with process ID \(app.pid.map(String.init) ?? "?") exposes no menu bar")
        }
        var top = AXCF.elements(read(bar)["AXChildren"])
        // The first menu bar item is always the Apple menu.
        if !includeAppleMenu, !top.isEmpty { top.removeFirst() }
        for item in top {
            let attributes = read(item)
            guard let title = AXCF.string(attributes["AXTitle"]), !title.isEmpty else { continue }
            if !walk(item, path: [title], depth: 1, visit) { return }
        }
    }

    /// Returns false once `visit` asked to stop.
    private func walk(_ element: AXElement, path: [String], depth: Int, _ visit: (Item) -> Bool) -> Bool {
        for child in AXCF.elements(read(element)["AXChildren"]) {
            let attributes = read(child)
            let role = AXCF.string(attributes["AXRole"])
            if role == "AXMenu" {
                if depth < Self.maxDepth, !walk(child, path: path, depth: depth + 1, visit) { return false }
                continue
            }
            guard role == "AXMenuBarItem" || role == "AXMenuItem" else { continue }
            guard let title = AXCF.string(attributes["AXTitle"]), !title.isEmpty else { continue }  // A separator.
            if !AXCF.elements(attributes["AXChildren"]).isEmpty {
                if depth < Self.maxDepth, !walk(child, path: path + [title], depth: depth + 1, visit) { return false }
            } else if !visit(Item(path: path + [title], attributes: attributes, element: child)) {
                return false
            }
        }
        return true
    }

    private func read(_ element: AXElement) -> [String: CFTypeRef] {
        element.setMessagingTimeout(timeout)
        if case .success(let values) = element.batch(Self.attributes) { return values }
        // Batched reads unsupported: one message per attribute.
        var values: [String: CFTypeRef] = [:]
        for name in Self.attributes { if let value = element.quick(name) { values[name] = value } }
        return values
    }

    /// The commands in menu order; `query` keeps those whose path contains it.
    func commands(query: String?, includeAppleMenu: Bool = false) throws -> [MenuCommand] {
        var commands: [MenuCommand] = []
        try items(includeAppleMenu: includeAppleMenu) { item in
            commands.append(MenuCommand(
                path: item.path,
                shortcut: MenuShortcut.chord(character: AXCF.string(item.attributes["AXMenuItemCmdChar"]),
                                             modifiers: (item.attributes["AXMenuItemCmdModifiers"] as? NSNumber)?.intValue),
                enabled: AXCF.bool(item.attributes["AXEnabled"]) == true,
                checked: !(AXCF.string(item.attributes["AXMenuItemMarkChar"]) ?? "").isEmpty
            ))
            return true
        }
        guard let query, !query.isEmpty else { return commands }
        return commands.filter { $0.pathText.range(of: query, options: [.caseInsensitive]) != nil }
    }

    /// The item at exactly `path`, Apple menu included.
    func item(at path: [String]) throws -> Item? {
        var found: Item?
        try items(includeAppleMenu: true) { item in
            if item.path == path { found = item }
            return found == nil
        }
        return found
    }

    /// The enabled item a Command chord runs, as arc-cua routes shortcuts: key equivalents only reach the front
    /// app, while pressing the item works in the background.
    func item(for chord: KeyChord) throws -> Item? {
        guard let wanted = MenuShortcut.bits(for: chord.modifiers), let character = chord.menuCharacter else { return nil }
        var found: Item?
        try items(includeAppleMenu: true) { item in
            let itemCharacter = AXCF.string(item.attributes["AXMenuItemCmdChar"])
            if let itemCharacter, itemCharacter.caseInsensitiveCompare(character) == .orderedSame,
               (item.attributes["AXMenuItemCmdModifiers"] as? NSNumber)?.intValue == wanted,
               AXCF.bool(item.attributes["AXEnabled"]) == true {
                found = item
            }
            return found == nil
        }
        return found
    }
}
