import Foundation
import HostKit

/// Protocol revisions and reserved names.
///
/// 2026-07-28 ("modern") has no handshake: every request names its version in `_meta`.
/// 2025-11-25 and 2025-06-18 ("legacy") negotiate once with `initialize`. The server speaks both.
public enum MCPProtocol {
    /// Revisions served statelessly, newest first.
    public static let modernVersions = ["2026-07-28"]
    /// Revisions served after an `initialize` handshake, newest first.
    public static let legacyVersions = ["2025-11-25", "2025-06-18"]
    /// Every revision this server speaks, newest first.
    public static var supportedVersions: [String] { modernVersions + legacyVersions }
    /// The legacy revision `initialize` answers with when it does not know the client's.
    public static let latestLegacyVersion = legacyVersions[0]
    /// The legacy revision assumed for requests that arrive before any `initialize`.
    public static let defaultLegacyVersion = "2025-06-18"

    /// The tasks extension's identifier (2026-07-28).
    public static let tasksExtension = "io.modelcontextprotocol/tasks"

    /// Whether a legacy revision has the core tasks utility (2025-11-25, experimental there).
    static func legacyHasTasks(_ version: String) -> Bool { version >= "2025-11-25" }

    /// Reserved `_meta` keys.
    enum Meta {
        static let protocolVersion = "io.modelcontextprotocol/protocolVersion"
        static let clientInfo = "io.modelcontextprotocol/clientInfo"
        static let clientCapabilities = "io.modelcontextprotocol/clientCapabilities"
        static let logLevel = "io.modelcontextprotocol/logLevel"
        static let serverInfo = "io.modelcontextprotocol/serverInfo"
        static let subscriptionID = "io.modelcontextprotocol/subscriptionId"
        static let relatedTask = "io.modelcontextprotocol/related-task"
        static let progressToken = "progressToken"
    }
}

/// How a request reached the server: after an `initialize` handshake, or with per-request metadata.
public enum ProtocolEra: Hashable, Sendable {
    case legacy(version: String)
    case modern(version: String)

    /// The protocol revision.
    public var version: String {
        switch self {
        case .legacy(let version), .modern(let version): return version
        }
    }

    /// Whether the request carried 2026-07-28-style metadata.
    public var isModern: Bool { if case .modern = self { return true }; return false }
}

/// A client or server's name and version, as `clientInfo` and `serverInfo` carry them.
public struct Implementation: Hashable, Sendable {
    public var name: String
    public var version: String
    public var title: String?

    public init(name: String, version: String, title: String? = nil) {
        self.name = name
        self.version = version
        self.title = title
    }

    /// Reads `clientInfo`; nil without a name.
    public init?(json: JSONValue?) {
        guard let name = json?["name"]?.stringValue else { return nil }
        self.init(name: name, version: json?["version"]?.stringValue ?? "", title: json?["title"]?.stringValue)
    }

    /// The implementation as JSON.
    public var json: JSONValue {
        var object: [String: JSONValue] = ["name": .string(name), "version": .string(version)]
        if let title { object["title"] = .string(title) }
        return .object(object)
    }
}

/// Syslog severities, as MCP logging uses them.
public enum LogLevel: String, CaseIterable, Comparable, Sendable {
    case debug, info, notice, warning, error, critical, alert, emergency

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}
