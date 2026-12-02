import Foundation
import HostKit

/// One command of an app's menu bar, such as File > Export > PDF….
public struct MenuCommand: Codable, Hashable, Sendable {
    /// Menu titles from the menu bar down: ["File", "Export", "PDF…"].
    public var path: [String]
    /// The key equivalent the menu shows, if any.
    public var shortcut: KeyChord?
    /// As the app last validated it; can be stale until its menu opens.
    public var enabled: Bool
    /// The item shows a check mark.
    public var checked: Bool

    /// A command as read from a menu.
    public init(path: [String], shortcut: KeyChord?, enabled: Bool, checked: Bool) {
        self.path = path; self.shortcut = shortcut; self.enabled = enabled; self.checked = checked
    }

    /// The path as arc-cua writes it: "File > Export > PDF…".
    public var pathText: String { path.joined(separator: " > ") }

    /// As arc-cua's `commands` tool renders it.
    public var compact: JSONValue {
        var data: [String: JSONValue] = ["path": .string(pathText)]
        if let shortcut { data["shortcut"] = .string(MenuShortcut.text(shortcut)) }
        if !enabled { data["enabled"] = false }
        if checked { data["checked"] = true }
        return .object(data)
    }
}

/// Menu paths as callers write them.
public enum MenuPath {
    /// "File > Export > PDF…" as ["File", "Export", "PDF…"]. Titles are trimmed; an empty path is invalid.
    public static func parse(_ text: String) throws -> [String] {
        let parts = text.split(separator: ">", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !parts.isEmpty, !parts.contains(where: \.isEmpty) else {
            throw HostError.invalidArguments("A menu path names each menu down to the command, such as \"File > Save\"; got \"\(text)\"")
        }
        return parts
    }

    /// A path given as text or as an array of titles.
    public static func parse(_ value: JSONValue) throws -> [String] {
        if let text = value.stringValue { return try parse(text) }
        if let array = value.arrayValue, !array.isEmpty, array.allSatisfy({ ($0.stringValue ?? "").isEmpty == false }) {
            return array.compactMap(\.stringValue).map { $0.trimmingCharacters(in: .whitespaces) }
        }
        throw HostError.invalidArguments("path must be a string such as \"File > Save\" or an array of menu titles")
    }
}

/// Menu item shortcuts (AXMenuItemCmdChar and AXMenuItemCmdModifiers) as key chords.
enum MenuShortcut {
    /// AXMenuItemCmdModifiers bits; Command is implied unless `noCommand` is set.
    static let shift = 1, option = 2, control = 4, noCommand = 8

    /// Menus store special keys as control characters or AppKit's private-use function keys.
    static let keyNames: [Character: String] = {
        var names: [Character: String] = [
            ",": "COMMA", ".": "PERIOD", "/": "SLASH", ";": "SEMICOLON", "'": "QUOTE", "[": "LEFT_BRACKET",
            "]": "RIGHT_BRACKET", "\\": "BACKSLASH", "-": "MINUS", "=": "EQUAL", "`": "GRAVE", " ": "SPACE",
            "\u{08}": "BACKSPACE", "\u{7F}": "BACKSPACE", "\r": "ENTER", "\u{03}": "ENTER", "\t": "TAB", "\u{1B}": "ESCAPE",
            "\u{F700}": "ARROW_UP", "\u{F701}": "ARROW_DOWN", "\u{F702}": "ARROW_LEFT", "\u{F703}": "ARROW_RIGHT",
            "\u{F728}": "DELETE", "\u{F729}": "HOME", "\u{F72B}": "END", "\u{F72C}": "PAGE_UP", "\u{F72D}": "PAGE_DOWN",
        ]
        for index in 0..<20 { names[Character(UnicodeScalar(0xF704 + index)!)] = "F\(index + 1)" }
        return names
    }()

    static func chord(character: String?, modifiers: Int?) -> KeyChord? {
        guard let character, let first = character.first else { return nil }
        let bits = modifiers ?? 0
        var set: KeyModifiers = []
        if bits & control != 0 { set.insert(.control) }
        if bits & option != 0 { set.insert(.option) }
        if bits & shift != 0 { set.insert(.shift) }
        if bits & noCommand == 0 { set.insert(.command) }
        let key = character.count == 1 ? keyNames[first] ?? character.uppercased() : character.uppercased()
        return KeyChord(key: key, modifiers: set)
    }

    /// The AXMenuItemCmdModifiers value a chord with Command has; nil for chords without Command.
    static func bits(for modifiers: KeyModifiers) -> Int? {
        guard modifiers.contains(.command) else { return nil }
        return (modifiers.contains(.shift) ? shift : 0) | (modifiers.contains(.option) ? option : 0) | (modifiers.contains(.control) ? control : 0)
    }

    /// arc-cua's spelling: MOD first, then CTRL, ALT, SHIFT ("MOD+SHIFT+S").
    static func text(_ chord: KeyChord) -> String {
        var parts: [String] = []
        if chord.modifiers.contains(.command) { parts.append("MOD") }
        if chord.modifiers.contains(.control) { parts.append("CTRL") }
        if chord.modifiers.contains(.option) { parts.append("ALT") }
        if chord.modifiers.contains(.shift) { parts.append("SHIFT") }
        return (parts + [chord.key]).joined(separator: "+")
    }
}
