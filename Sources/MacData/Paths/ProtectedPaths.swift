import Foundation
import HostKit

/// Locations the host's data tier must not read or change: keychains, privacy databases, private keys,
/// the system volume and the host's own state. `FileOps`, `Shell` (working directory) and `URLOpener`
/// share these rules; a refusal is `policy_denied`.
public struct ProtectedPaths: Sendable, Hashable {
    public enum Level: String, Codable, Sendable {
        /// Neither read nor written.
        case noAccess = "no_access"
        /// Read, never written.
        case readOnly = "read_only"
        /// An exception carved out of a broader rule (`/usr/local` inside `/usr`).
        case allowed
    }

    public enum Access: String, Codable, Sendable { case read, write }

    public struct Rule: Codable, Sendable, Hashable {
        /// Canonical absolute path; the rule covers it and everything below it.
        public var path: String
        public var level: Level
        public var reason: String

        public init(path: String, level: Level, reason: String) {
            self.path = PathResolver.canonical(path)
            self.level = level
            self.reason = reason
        }
    }

    public private(set) var rules: [Rule]

    public init(rules: [Rule]) { self.rules = rules }

    /// The host's default rules for the current user.
    public static var standard: ProtectedPaths {
        let home = PathResolver.home
        return ProtectedPaths(rules: [
            Rule(path: home + "/Library/Keychains", level: .noAccess, reason: "keychains hold the user's secrets"),
            Rule(path: "/Library/Keychains", level: .noAccess, reason: "keychains hold the system's secrets"),
            Rule(path: home + "/Library/Application Support/com.apple.TCC", level: .noAccess, reason: "the privacy (TCC) database"),
            Rule(path: "/Library/Application Support/com.apple.TCC", level: .noAccess, reason: "the system privacy (TCC) database"),
            Rule(path: home + "/.ssh", level: .noAccess, reason: "SSH private keys"),
            Rule(path: home + "/.gnupg", level: .noAccess, reason: "GnuPG private keys"),
            Rule(path: "/.vol", level: .noAccess, reason: "volfs paths bypass path checks"),
            Rule(path: home + "/Library/Application Support/Third Hand", level: .readOnly, reason: "the host's own state and backups"),
            Rule(path: "/System", level: .readOnly, reason: "the sealed system volume"),
            Rule(path: "/usr", level: .readOnly, reason: "system software"),
            Rule(path: "/usr/local", level: .allowed, reason: "user-installed software"),
            Rule(path: "/bin", level: .readOnly, reason: "system software"),
            Rule(path: "/sbin", level: .readOnly, reason: "system software"),
            Rule(path: "/private/etc", level: .readOnly, reason: "system configuration"),
            Rule(path: "/private/var/db", level: .readOnly, reason: "system databases"),
            Rule(path: "/Library/Apple", level: .readOnly, reason: "Apple system components"),
        ])
    }

    /// These rules plus one more.
    public func adding(_ path: String, _ level: Level, reason: String) -> ProtectedPaths {
        ProtectedPaths(rules: rules + [Rule(path: path, level: level, reason: reason)])
    }

    /// The most specific rule covering a canonical path, if any.
    public func rule(covering canonicalPath: String) -> Rule? {
        let path = canonicalPath.lowercased()
        // Paths are compared case-insensitively: the default APFS volume is, so `/SYSTEM` is `/System`.
        return rules
            .filter { rule in
                let base = rule.path.lowercased()
                return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
            }
            .max { $0.path.count < $1.path.count }
    }

    /// Whether `access` to the path is allowed.
    public func allows(_ path: String, _ access: Access, followFinal: Bool = true) -> Bool {
        guard let absolute = try? PathResolver.absolute(path) else { return false }
        return denial(PathResolver.canonical(absolute, followFinal: followFinal), access) == nil
    }

    /// The canonical path, or `policy_denied` when a rule forbids the access. Relative paths are `invalid_arguments`.
    @discardableResult
    public func check(_ path: String, _ access: Access, followFinal: Bool = true) throws -> String {
        let canonical = PathResolver.canonical(try PathResolver.absolute(path), followFinal: followFinal)
        if let rule = denial(canonical, access) {
            throw HostError(.policyDenied, "\(access == .read ? "Reading" : "Changing") \(path) is not allowed: \(rule.reason)",
                            details: ["path": .string(canonical), "rule": .string(rule.path), "level": .string(rule.level.rawValue)])
        }
        return canonical
    }

    func denial(_ canonical: String, _ access: Access) -> Rule? {
        guard let rule = rule(covering: canonical) else { return nil }
        switch (rule.level, access) {
        case (.noAccess, _), (.readOnly, .write): return rule
        default: return nil
        }
    }
}
