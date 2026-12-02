import Foundation
import HostKit

/// Something to put in the audit log: who asked for what, on which target, what policy said and how it ended.
public struct AuditEvent: Sendable {
    public var task: String?
    public var caller: String?
    public var op: String
    public var target: String?
    /// allow, deny, needs_approval, approved, denied…
    public var decision: String?
    /// The channel that carried the action, such as "accessibility/ax.press".
    public var channel: String?
    /// done, failed, refused, started, cancelled…
    public var status: String?
    public var errorCode: String?
    /// Extra context (approval id, action hash, cleanup counts). Redacted like everything else.
    public var detail: JSONValue?

    public init(task: String? = nil, caller: String? = nil, op: String, target: String? = nil, decision: String? = nil,
                channel: String? = nil, status: String? = nil, errorCode: String? = nil, detail: JSONValue? = nil) {
        self.task = task; self.caller = caller; self.op = op; self.target = target; self.decision = decision
        self.channel = channel; self.status = status; self.errorCode = errorCode; self.detail = detail
    }
}

/// One line of the audit log. `hash` is SHA-256 of `prev` followed by the record's canonical JSON without
/// `prev` and `hash`, so changing, removing or reordering any record breaks the chain after it.
public struct AuditRecord: Codable, Hashable, Sendable {
    public var seq: Int
    /// ISO 8601, UTC, with milliseconds.
    public var time: String
    public var task: String?
    public var caller: String?
    public var op: String
    public var target: String?
    public var decision: String?
    public var channel: String?
    public var status: String?
    public var errorCode: String?
    public var detail: JSONValue?
    public var prev: String
    public var hash: String

    enum CodingKeys: String, CodingKey {
        case seq, time, task, caller, op, target, decision, channel, status, detail, prev, hash
        case errorCode = "error_code"
    }

    /// The hash of a record's JSON object, from the object itself so that added fields count too.
    static func chainHash(prev: String, object: [String: JSONValue]) -> String {
        var body = object
        body["prev"] = nil
        body["hash"] = nil
        return HostHash.hex(prev + JSONValue.object(body).jsonString())
    }

    /// The first `prev` of a log.
    public static let genesis = String(repeating: "0", count: 64)
}

extension ChannelUse {
    /// "tier/mechanism", as the audit log records channels.
    public var auditName: String { "\(tier.name)/\(mechanism)" }
}
