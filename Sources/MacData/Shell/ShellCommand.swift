import Foundation
import HostKit

/// What to run. Argument vectors run directly, so nothing in them is ever interpreted by a shell;
/// a login shell runs only when the caller asks for one.
public enum ShellCommand: Codable, Hashable, Sendable {
    /// An executable and its arguments, run without a shell. A bare name is looked up on the child's PATH.
    case argv([String])
    /// A script run by `/bin/zsh -lc`, with the user's login environment.
    case loginShell(String)

    /// The argument vector that is actually executed.
    public var argv: [String] {
        switch self {
        case .argv(let argv): return argv
        case .loginShell(let script): return ["/bin/zsh", "-lc", script]
        }
    }

    /// A short label for logs and the ledger: the executable's name only, never its arguments.
    public var label: String {
        guard let first = argv.first else { return "" }
        return URL(fileURLWithPath: first).lastPathComponent
    }

    /// One argument quoted for zsh (and any POSIX shell), so it reaches the program unchanged.
    public static func quote(_ argument: String) -> String {
        guard !argument.isEmpty else { return "''" }
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")
        if argument.unicodeScalars.allSatisfy(safe.contains) { return argument }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// An argument vector as one shell command line that runs exactly that vector.
    public static func join(_ argv: [String]) -> String { argv.map(quote).joined(separator: " ") }

    func validated() throws -> [String] {
        let argv = self.argv
        guard let first = argv.first, !first.isEmpty else { throw HostError.invalidArguments("command must not be empty") }
        guard !argv.contains(where: { $0.contains("\0") }) else { throw HostError.invalidArguments("arguments must not contain NUL") }
        return argv
    }
}
