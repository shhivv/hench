import Foundation

/// Modifier keys. Raw values are Quartz event flag masks (CGEventFlags), so they can be set on events directly.
/// MOD is Command on macOS, as in arc-cua's chord syntax.
public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }

    public static let shift = KeyModifiers(rawValue: 0x0002_0000)
    public static let control = KeyModifiers(rawValue: 0x0004_0000)
    public static let option = KeyModifiers(rawValue: 0x0008_0000)
    public static let command = KeyModifiers(rawValue: 0x0010_0000)

    /// From arc-cua names: MOD, CTRL, ALT, SHIFT (CMD, COMMAND, OPTION, CONTROL accepted too).
    public init(names: [String]) throws {
        var result: KeyModifiers = []
        for name in names {
            guard let modifier = KeyModifiers.named(name) else {
                throw HostError.invalidArguments("Unknown modifier \(name); use MOD, CTRL, ALT or SHIFT")
            }
            result.insert(modifier)
        }
        self = result
    }

    public static func named(_ name: String) -> KeyModifiers? {
        switch name.uppercased() {
        case "MOD", "CMD", "COMMAND", "META": return .command
        case "CTRL", "CONTROL": return .control
        case "ALT", "OPTION", "OPT": return .option
        case "SHIFT": return .shift
        default: return nil
        }
    }

    /// arc-cua names, in the order macOS menus show the symbols.
    public var names: [String] {
        var names: [String] = []
        if contains(.control) { names.append("CTRL") }
        if contains(.option) { names.append("ALT") }
        if contains(.shift) { names.append("SHIFT") }
        if contains(.command) { names.append("MOD") }
        return names
    }
}

/// One key with modifiers, such as ENTER or MOD+SHIFT+S. The syntax is arc-cua's.
public struct KeyChord: Codable, Hashable, Sendable, CustomStringConvertible {
    public var modifiers: KeyModifiers
    /// The key's arc-cua name: A–Z, 0–9, F1–F20, ENTER, ARROW_DOWN…
    public var key: String

    public init(key: String, modifiers: KeyModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Parse a chord. A lone key is accepted (ENTER); single characters may be lower case.
    public init(parsing text: String) throws {
        let parts = text.split(separator: "+", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let last = parts.last, !last.isEmpty else { throw HostError.invalidArguments("Empty key chord \(text)") }
        var modifiers: KeyModifiers = []
        for name in parts.dropLast() {
            guard let modifier = KeyModifiers.named(name) else {
                throw HostError.invalidArguments("Unknown modifier \(name) in \(text); use MOD, CTRL, ALT or SHIFT")
            }
            guard !modifiers.contains(modifier) else {
                throw HostError.invalidArguments("A chord cannot repeat a modifier: \(text)")
            }
            modifiers.insert(modifier)
        }
        let key = KeyChord.canonicalName(last)
        guard KeyChord.keyCodes[key] != nil else {
            throw HostError.invalidArguments("Unsupported key \(last); use names such as ENTER, TAB, ARROW_DOWN, F5, A")
        }
        self.init(key: key, modifiers: modifiers)
    }

    /// The macOS virtual key code (kVK_*).
    public var keyCode: UInt16 { KeyChord.keyCodes[key] ?? 0 }

    public var description: String { (modifiers.names + [key]).joined(separator: "+") }

    /// The character a menu shows for this key (S, comma, return symbol…), for matching shortcuts to menu items.
    public var menuCharacter: String? { KeyChord.menuCharacters[key] ?? (key.count == 1 ? key : nil) }

    static func canonicalName(_ raw: String) -> String {
        let upper = raw.uppercased()
        if let alias = aliases[upper] { return alias }
        if raw.count == 1, let symbol = symbolNames[raw] { return symbol }
        return upper
    }

    static let aliases: [String: String] = [
        "RETURN": "ENTER", "ESC": "ESCAPE", "UP": "ARROW_UP", "DOWN": "ARROW_DOWN", "LEFT": "ARROW_LEFT",
        "RIGHT": "ARROW_RIGHT", "PAGEUP": "PAGE_UP", "PAGEDOWN": "PAGE_DOWN", "FORWARD_DELETE": "DELETE",
        "DEL": "DELETE", "BACK": "BACKSPACE",
    ]

    static let symbolNames: [String: String] = [
        "-": "MINUS", "=": "EQUAL", "[": "LEFT_BRACKET", "]": "RIGHT_BRACKET", "\\": "BACKSLASH",
        ";": "SEMICOLON", "'": "QUOTE", ",": "COMMA", ".": "PERIOD", "/": "SLASH", "`": "GRAVE", " ": "SPACE",
    ]

    static let menuCharacters: [String: String] = [
        "MINUS": "-", "EQUAL": "=", "LEFT_BRACKET": "[", "RIGHT_BRACKET": "]", "BACKSLASH": "\\",
        "SEMICOLON": ";", "QUOTE": "'", "COMMA": ",", "PERIOD": ".", "SLASH": "/", "GRAVE": "`",
    ]

    /// ANSI virtual key codes by arc-cua key name.
    public static let keyCodes: [String: UInt16] = {
        var codes: [String: UInt16] = [
            "ENTER": 36, "ESCAPE": 53, "TAB": 48, "SPACE": 49, "BACKSPACE": 51, "DELETE": 117,
            "ARROW_LEFT": 123, "ARROW_RIGHT": 124, "ARROW_DOWN": 125, "ARROW_UP": 126,
            "HOME": 115, "END": 119, "PAGE_UP": 116, "PAGE_DOWN": 121,
            "A": 0, "B": 11, "C": 8, "D": 2, "E": 14, "F": 3, "G": 5, "H": 4, "I": 34, "J": 38, "K": 40,
            "L": 37, "M": 46, "N": 45, "O": 31, "P": 35, "Q": 12, "R": 15, "S": 1, "T": 17, "U": 32,
            "V": 9, "W": 13, "X": 7, "Y": 16, "Z": 6,
            "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25,
            "MINUS": 27, "EQUAL": 24, "LEFT_BRACKET": 33, "RIGHT_BRACKET": 30, "BACKSLASH": 42,
            "SEMICOLON": 41, "QUOTE": 39, "COMMA": 43, "PERIOD": 47, "SLASH": 44, "GRAVE": 50,
            "KEYPAD_ENTER": 76,
        ]
        let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        for (index, code) in functionKeys.enumerated() { codes["F\(index + 1)"] = code }
        return codes
    }()
}
