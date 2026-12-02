import Foundation
import HostKit

/// Risks an operation carries beyond its element's label: its own name and the shortcuts it presses.
public enum RiskHints {
    /// Risks named by the op itself: `app_quit` closes, `file_trash` deletes, `mail_send` sends.
    public static func of(op: String) -> Set<RiskCategory> {
        RiskCategory.of(label: op.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " "))
    }

    /// Shortcuts that quit, close, delete or send in most Mac apps.
    public static let chords: [KeyChord: Set<RiskCategory>] = [
        KeyChord(key: "Q", modifiers: [.command]): [.close],
        KeyChord(key: "W", modifiers: [.command]): [.close],
        KeyChord(key: "W", modifiers: [.command, .shift]): [.close],
        KeyChord(key: "W", modifiers: [.command, .option]): [.close],
        KeyChord(key: "BACKSPACE", modifiers: [.command]): [.delete],
        KeyChord(key: "DELETE", modifiers: [.command]): [.delete],
        KeyChord(key: "BACKSPACE", modifiers: [.command, .shift]): [.delete],
        KeyChord(key: "BACKSPACE", modifiers: [.command, .option]): [.delete],
        KeyChord(key: "D", modifiers: [.command, .shift]): [.send],
        KeyChord(key: "ENTER", modifiers: [.command]): [.send],
        KeyChord(key: "ENTER", modifiers: [.command, .shift]): [.send],
    ]

    /// Risks implied by a shortcut, such as ⌘Q (close) or ⌘⌫ (delete).
    public static func of(chord: KeyChord) -> Set<RiskCategory> { chords[chord] ?? [] }
}
