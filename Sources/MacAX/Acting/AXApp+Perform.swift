import ApplicationServices
import Foundation
import HostKit
import MacSystem

extension AXApp {
    /// Perform one action on an element of `snapshot`, in the snapshot's window: through accessibility when it can
    /// (press, set value, focus, the element's own actions, menu shortcuts, scroll bars), otherwise through `input`
    /// at the element's centre, as arc-cua chooses. The target is checked first and fails with `stale_state` when it
    /// no longer means what it did. Input needs the window on a display; the caller brings it there.
    @discardableResult
    public func perform(
        _ kind: ActionKind, element id: String? = nil, in snapshot: Snapshot, value: JSONValue? = nil, key: KeyChord? = nil,
        direction: String? = nil, modifiers: KeyModifiers = [], input: InputDelivering? = nil
    ) throws -> ChannelUse {
        let window = try check(snapshot, element: id)
        return try sync {
            let state = state(for: window)
            if let id, case .stale(let reason) = try targetFreshness(id, in: snapshot, window: window) {
                throw HostError(.staleState, reason)
            }
            let acting = Acting(pid: pid, window: window, state: state, input: input)
            switch kind {
            case .wait:
                Thread.sleep(forTimeInterval: 0.1)
                return ChannelUse(.accessibility, "wait")
            case .pressKey:
                guard let key else { throw HostError.invalidArguments("PRESS_KEY requires a key") }
                return try acting.requireInput("PRESS_KEY").press(acting.target, chord: key)
            case .hotkey:
                guard let key else { throw HostError.invalidArguments("HOTKEY requires a hotkey such as MOD+S") }
                return try hotkey(key, acting)
            case .scroll:
                return try scroll(direction ?? "DOWN", near: id.flatMap { state.refs[$0] }, acting)
            case .dragTo, .dragBy:
                throw HostError.unsupported("\(kind.rawValue) has no accessibility equivalent; drag with input events")
            default:
                break
            }
            guard let id else { throw HostError.invalidArguments("\(kind.rawValue) requires a target element") }
            guard let ref = state.refs[id] else { throw HostError(.staleState, "Target no longer exists") }
            switch kind {
            case .click: return try click(ref, modifiers: modifiers, acting)
            case .doubleClick: return try pointer(ref, count: 2, button: .left, fallback: "AXOpen", acting)
            case .rightClick: return try pointer(ref, count: 1, button: .right, fallback: "AXShowMenu", acting)
            case .typeText, .setValue: return try enter(kind, value, into: ref, id: id, acting)
            case .focus:
                try ref.write("AXFocused", kCFBooleanTrue)
                return ChannelUse(.accessibility, "ax.focus")
            default:
                return try native(kind, ref, id: id)
            }
        }
    }

    /// arc-cua's CLICK: AXPress when offered, else a click at the element's centre. A modified click must be a real
    /// click, since AXPress ignores modifiers.
    private func click(_ ref: AXElement, modifiers: KeyModifiers, _ acting: Acting) throws -> ChannelUse {
        if modifiers.isEmpty, liveActions(ref).contains("AXPress") {
            let isMenuItem = AXCF.string(ref.quick("AXRole")) == "AXMenuItem"
            let marker = hub.journal.sequence
            try axAction(ref, "AXPress")
            if isMenuItem { waitForMenuToClose(ref, after: marker) }
            return ChannelUse(.accessibility, "ax.press")
        }
        let input = try acting.requireInput(modifiers.isEmpty ? "A click on an element without AXPress" : "A modified click")
        let point = try Acting.centre(of: ref, for: modifiers.isEmpty ? "Click" : "Modified click")
        return try input.click(acting.target, at: point, button: .left, count: 1, modifiers: modifiers)
    }

    /// DOUBLE_CLICK and RIGHT_CLICK are pointer clicks in arc-cua; without input, the element's own action
    /// (AXOpen, AXShowMenu) does the same job.
    private func pointer(_ ref: AXElement, count: Int, button: MouseButton, fallback: String, _ acting: Acting) throws -> ChannelUse {
        if let input = acting.input {
            let point = try Acting.centre(of: ref, for: count == 2 ? "DOUBLE_CLICK" : "RIGHT_CLICK")
            return try input.click(acting.target, at: point, button: button, count: count, modifiers: [])
        }
        guard liveActions(ref).contains(fallback) else {
            throw HostError.unsupported("\(count == 2 ? "DOUBLE_CLICK" : "RIGHT_CLICK") needs input events, and the element offers no \(fallback)")
        }
        try axAction(ref, fallback)
        return ChannelUse(.accessibility, fallback == "AXOpen" ? "ax.open" : "ax.show_menu")
    }

    /// The element's own accessibility actions, offered as action kinds of their own.
    private func native(_ kind: ActionKind, _ ref: AXElement, id: String) throws -> ChannelUse {
        let names: [ActionKind: String] = [
            .showMenu: "AXShowMenu", .increment: "AXIncrement", .decrement: "AXDecrement", .pick: "AXPick",
            .confirm: "AXConfirm", .cancel: "AXCancel", .scrollToVisible: "AXScrollToVisible",
        ]
        guard let action = names[kind] else { throw HostError.unsupported("macOS accessibility cannot execute \(kind.rawValue)") }
        guard liveActions(ref).contains(action) else {
            throw HostError(.actionNotOffered, "\(id) does not offer \(action)")
        }
        try axAction(ref, action)
        return ChannelUse(.accessibility, "ax." + action.dropFirst(2).lowercased())
    }

    /// Command chords go through the app's menu when an item has them, since key equivalents only reach the front
    /// app; MOD+A selects a field's text through accessibility.
    func hotkey(_ chord: KeyChord, _ acting: Acting) throws -> ChannelUse {
        if chord.modifiers == [.command], chord.key == "A", let field = timedElement(element.quick("AXFocusedUIElement")),
           selectAll(field) {
            return ChannelUse(.accessibility, "ax.select_all")
        }
        if chord.modifiers.contains(.command), let item = try? menus.item(for: chord) {
            try pressDelivered(item.element, "AXPress")
            return ChannelUse(.accessibility, "menu")
        }
        return try acting.requireInput("HOTKEY \(chord)").press(acting.target, chord: chord)
    }

    /// arc-cua's SCROLL: most of a page by the scroll bar of the scroll area (the one around `near`, else the
    /// largest), else scroll events at its centre or the window's.
    private func scroll(_ direction: String, near ref: AXElement?, _ acting: Acting) throws -> ChannelUse {
        let direction = direction.uppercased()
        let deltas: [String: (Double, Double)] = ["UP": (0, 450), "DOWN": (0, -450), "LEFT": (450, 0), "RIGHT": (-450, 0)]
        guard let (dx, dy) = deltas[direction] else { throw HostError.invalidArguments("Unknown scroll direction: \(direction)") }
        let near = ref.flatMap { try? Acting.centre(of: $0, for: "SCROLL") }
        if scrollByBar(direction, near: near, refs: acting.state.refs) { return ChannelUse(.accessibility, "ax.scroll_bar") }
        let input = try acting.requireInput("Scrolling this window")
        guard let point = near ?? acting.target.windowBounds?.center else {
            throw HostError.unsupported("SCROLL requires a resolvable window position")
        }
        return try input.scroll(acting.target, at: point, dx: dx, dy: dy)
    }
}
