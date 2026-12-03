import Foundation
import HostKit

/// A risky action waiting for a person to approve it out of band (the Mac's own UI or a phone).
public struct ApprovalRequest: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var taskID: String?
    /// The policy engine's hash of the exact action; approving must present the same hash.
    public var actionHash: String
    /// What will happen, for the person deciding. Redacted.
    public var summary: String
    public var op: String?
    public var target: String?
    public var risks: [RiskCategory]
    public var createdAtMs: Int64
    public var expiresAtMs: Int64
    /// The app, window and control the action is about, for showing it to the person deciding.
    public var subject: ApprovalSubject?

    public init(id: String = UUID().uuidString, taskID: String?, actionHash: String, summary: String, op: String? = nil,
                target: String? = nil, risks: [RiskCategory] = [], createdAtMs: Int64, expiresAtMs: Int64,
                subject: ApprovalSubject? = nil) {
        self.id = id; self.taskID = taskID; self.actionHash = actionHash; self.summary = summary; self.op = op
        self.target = target; self.risks = risks; self.createdAtMs = createdAtMs; self.expiresAtMs = expiresAtMs
        self.subject = subject
    }

    enum CodingKeys: String, CodingKey {
        case id, summary, op, target, risks, subject
        case taskID = "task_id", actionHash = "action_hash", createdAtMs = "created_at_ms", expiresAtMs = "expires_at_ms"
    }
}

/// What an approval is about, as the person deciding sees it: where the action happens and what it triggers.
/// The control's label is read from the screen, so it is shown, never trusted.
public struct ApprovalSubject: Codable, Hashable, Sendable {
    public var appName: String?
    public var bundleID: String?
    public var pid: Int32?
    public var windowID: UInt32?
    /// The label of the control the action presses or chooses.
    public var control: String?
    /// The key chord the action presses, such as "MOD+ENTER".
    public var chord: String?
    /// What the action does, in a line, when the operation can say (an email's recipient and subject).
    public var action: String?

    public init(appName: String? = nil, bundleID: String? = nil, pid: Int32? = nil, windowID: UInt32? = nil,
                control: String? = nil, chord: String? = nil, action: String? = nil) {
        self.appName = appName; self.bundleID = bundleID; self.pid = pid; self.windowID = windowID
        self.control = control; self.chord = chord; self.action = action
    }

    enum CodingKeys: String, CodingKey {
        case pid, control, chord, action
        case appName = "app_name", bundleID = "bundle_id", windowID = "window_id"
    }
}

/// How an approval ended.
public enum ApprovalDecision: String, Codable, Sendable {
    case approved, denied, expired
    /// The task stopped before anyone decided.
    case cancelled
}

/// Checks that an approval is genuine before the host acts on it. A phone verifier will check a signature
/// over the request id and action hash; the local one trusts the channel it is called through.
public protocol ApprovalVerifier: Sendable {
    func verify(_ request: ApprovalRequest, signature: String?) async -> Bool
}

/// Trusts approvals from this Mac's own UI. The server must route only that UI's approvals to it, never a planner's.
public struct LocalApprovalVerifier: ApprovalVerifier {
    public init() {}
    /// Accepts every approval: local approvals come from the app's own UI.
    public func verify(_ request: ApprovalRequest, signature: String?) async -> Bool { true }
}
