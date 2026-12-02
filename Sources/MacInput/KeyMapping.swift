import CoreGraphics
import HostKit

public extension KeyModifiers {
    /// The Quartz event flags for these modifiers (arc-cua's `modifier_flags`). The raw values already are CGEventFlags.
    var eventFlags: CGEventFlags { CGEventFlags(rawValue: rawValue) }

    /// The modifiers held in a set of event flags; other flag bits are ignored.
    init(eventFlags: CGEventFlags) {
        self = KeyModifiers(rawValue: eventFlags.rawValue).intersection([.shift, .control, .option, .command])
    }

    /// The value of a menu item's AXMenuItemCmdModifiers for this chord: shift 1, option 2, control 4, Command implied.
    var menuModifierMask: Int {
        (contains(.shift) ? 1 : 0) | (contains(.option) ? 2 : 0) | (contains(.control) ? 4 : 0)
    }

    /// Virtual key codes of the modifier keys, in the order a person presses them.
    var keyCodes: [CGKeyCode] {
        var codes: [CGKeyCode] = []
        if contains(.command) { codes.append(55) }
        if contains(.shift) { codes.append(56) }
        if contains(.option) { codes.append(58) }
        if contains(.control) { codes.append(59) }
        return codes
    }
}

public extension KeyChord {
    /// The chord's virtual key code as Quartz takes it.
    var cgKeyCode: CGKeyCode { CGKeyCode(keyCode) }

    /// The chord's modifiers as event flags.
    var eventFlags: CGEventFlags { modifiers.eventFlags }

    /// Parses arc-cua modifier names (MOD, SHIFT, ALT, CTRL) into event flags, rejecting unknown names.
    static func eventFlags(names: [String]) throws -> CGEventFlags {
        try KeyModifiers(names: names).eventFlags
    }
}

/// One key press to post: a virtual key code, the text it carries, and explicit flags.
struct KeyStroke: Equatable {
    var code: CGKeyCode
    var text: [UniChar]?
    var flags: CGEventFlags

    init(code: CGKeyCode, text: [UniChar]? = nil, flags: CGEventFlags = []) {
        self.code = code; self.text = text; self.flags = flags
    }
}

/// How text becomes key events. Each character is one key press carrying its text
/// (`CGEventKeyboardSetUnicodeString`), so the result does not depend on the keyboard layout.
enum KeyPlan {
    /// Characters typed per focus loan; key focus goes back to the user's window between bursts (arc-cua).
    static let burst = 16
    /// UTF-16 units one key event carries; longer characters are split on scalar boundaries.
    static let maxUnits = 20

    /// One stroke per character, with explicit empty flags so a held modifier never turns text into shortcuts.
    /// Line breaks and tabs use their own keys, since apps that read key codes would see an "A" otherwise.
    static func strokes(for text: String) -> [KeyStroke] {
        var strokes: [KeyStroke] = []
        for character in text {
            switch character {
            case "\n", "\r", "\r\n": strokes.append(KeyStroke(code: 36, text: [13]))
            case "\t": strokes.append(KeyStroke(code: 48, text: [9]))
            default:
                for piece in pieces(of: character) { strokes.append(KeyStroke(code: 0, text: piece)) }
            }
        }
        return strokes
    }

    /// Strokes grouped into bursts of `burst` characters.
    static func bursts(for text: String) -> [[KeyStroke]] {
        let all = strokes(for: text)
        return stride(from: 0, to: all.count, by: burst).map { Array(all[$0..<min($0 + burst, all.count)]) }
    }

    static func pieces(of character: Character) -> [[UniChar]] {
        let units = Array(String(character).utf16)
        guard units.count > maxUnits else { return [units] }
        var pieces: [[UniChar]] = []
        var current: [UniChar] = []
        for scalar in character.unicodeScalars {
            let scalarUnits = Array(String(scalar).utf16)
            if current.count + scalarUnits.count > maxUnits {
                pieces.append(current)
                current = []
            }
            current += scalarUnits
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }
}
