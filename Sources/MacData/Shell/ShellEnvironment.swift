import Foundation
import HostKit

/// The environment a child process gets. It starts from a short allowlist of the host's variables, so
/// tokens, API keys and agent sockets in the host's environment never leak into commands a planner wrote;
/// anything else must be passed explicitly.
public enum ShellEnvironment {
    /// Host variables a child inherits by default. `LC_*` locale variables are inherited too.
    public static let inheritedNames: Set<String> = [
        "HOME", "USER", "LOGNAME", "SHELL", "PATH", "TMPDIR", "LANG", "TZ", "__CF_USER_TEXT_ENCODING",
    ]

    /// Directories added to PATH when missing: an app launched from Finder gets only the system ones.
    static let standardPath = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    /// Names that look like secrets. They are never inherited, even if a future allowlist entry matched.
    public static func looksSecret(_ name: String) -> Bool {
        let upper = name.uppercased()
        let markers = ["TOKEN", "SECRET", "PASSWORD", "PASSWD", "CREDENTIAL", "API_KEY", "APIKEY", "PRIVATE_KEY", "AUTH", "COOKIE", "SESSION"]
        if markers.contains(where: upper.contains) { return true }
        return upper.hasSuffix("_KEY") || upper.hasSuffix("_PASS") || upper == "SSH_AUTH_SOCK"
    }

    /// The child's environment: the allowlisted host variables, then `inherit` (host variables the caller
    /// names), then `explicit` values, which win.
    public static func make(
        host: [String: String] = ProcessInfo.processInfo.environment, inherit: [String] = [], explicit: [String: String] = [:]
    ) throws -> [String: String] {
        var result: [String: String] = [:]
        for (name, value) in host where (inheritedNames.contains(name) || name.hasPrefix("LC_")) && !looksSecret(name) {
            result[name] = value
        }
        for name in inherit { if let value = host[name] { result[name] = value } }
        for (name, value) in explicit {
            guard !name.isEmpty, !name.contains("="), !name.contains("\0"), !value.contains("\0") else {
                throw HostError.invalidArguments("Invalid environment variable name or value: \(name)")
            }
            result[name] = value
        }
        if result["HOME"] == nil { result["HOME"] = PathResolver.home }
        result["PATH"] = completedPath(result["PATH"])
        return result
    }

    static func completedPath(_ path: String?) -> String {
        var parts = (path ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty }
        for directory in standardPath where !parts.contains(directory) { parts.append(directory) }
        return parts.joined(separator: ":")
    }

    /// The executable a name refers to: a path is used as given, a bare name is looked up on `path`.
    static func resolveExecutable(_ name: String, path: String?) throws -> String {
        func runnable(_ candidate: String) -> Bool {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory) && !isDirectory.boolValue
                && access(candidate, X_OK) == 0
        }
        if name.contains("/") {
            let absolute = try PathResolver.absolute(name)
            guard runnable(absolute) else { throw HostError.notFound("No executable at \(name)") }
            return absolute
        }
        for directory in (path ?? "").split(separator: ":") {
            let candidate = String(directory) + "/" + name
            if runnable(candidate) { return candidate }
        }
        throw HostError.notFound("\(name) was not found on PATH")
    }
}
