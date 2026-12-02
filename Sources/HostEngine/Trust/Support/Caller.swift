import Foundation

/// Who asked the host to do something. Remote callers (another machine, a phone, a cloud planner) get
/// stricter defaults than a local client.
public struct Caller: Codable, Hashable, Sendable, CustomStringConvertible {
    /// Whether the request came from this Mac or over the network.
    public enum Kind: String, Codable, Sendable { case local, remote }

    public var kind: Kind
    /// The client's own name, such as "claude-desktop" or "phone", for the audit log.
    public var name: String?

    public init(_ kind: Kind, name: String? = nil) {
        self.kind = kind
        self.name = name
    }

    public static let local = Caller(.local)
    public static let remote = Caller(.remote)

    public var description: String { name.map { "\(kind.rawValue):\($0)" } ?? kind.rawValue }
}
