import Foundation
import Security

/// Asking macOS for Accessibility and Screen Recording. The first time, Hench leaves it to macOS's own prompt, which
/// has its own "Open System Settings" button: System Settings opened by Hench at the same moment can show its list from
/// before the request, without Hench in it, until it is quit and opened again. macOS prompts only once (Screen
/// Recording's request prompts the first time an app asks, and not after), so from then on, or once the person
/// refused, Hench opens System Settings itself.
///
/// macOS doesn't say whether a permission was refused or never asked for, and Hench never reads its privacy records, so
/// Hench remembers in defaults that it asked, and as which copy: macOS knows an app by its signature, and a copy signed
/// differently is a new app it prompts for again.
struct PermissionAsking {
    enum Permission: String, CaseIterable {
        case accessibility = "Accessibility"
        case screenRecording = "ScreenRecording"
    }

    enum Next: Equatable {
        /// macOS shows its own prompt.
        case macOSPrompts
        /// macOS won't prompt again: open System Settings.
        case openSettings
    }

    /// The defaults keys. "Erase everything" keeps them, since what they record is macOS's, which it doesn't erase.
    static var keys: [String] { Permission.allCases.map(key) }

    static func key(_ permission: Permission) -> String { "AskedMacOSFor" + permission.rawValue }

    var defaults: UserDefaults = .standard
    /// The signature of the copy asking, as macOS's privacy settings know it.
    var signature: String = Self.currentSignature

    func next(_ permission: Permission) -> Next {
        defaults.string(forKey: Self.key(permission)) == signature ? .openSettings : .macOSPrompts
    }

    /// Records that macOS was asked (and showed its prompt) for this copy.
    func asked(_ permission: Permission) {
        defaults.set(signature, forKey: Self.key(permission))
    }

    /// This copy's designated requirement: its bundle ID and signing certificate, or its code's hash when it isn't
    /// signed with a certificate. Empty when it can't be read.
    static let currentSignature: String = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text
        else { return "" }
        return text as String
    }()
}
