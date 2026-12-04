import Foundation
import HostKit

/// What kind of operation a request is, for the switches administrators control.
public enum OpClass: String, Codable, CaseIterable, Sendable {
    /// Reading the screen or the accessibility tree.
    case observe
    /// Semantic actions on elements (accessibility press, set value, menu commands).
    case act
    /// Coordinate and keyboard tools: click_at, drag, scroll_at, press, type_text.
    case rawInput = "raw_input"
    /// AppleScript, JXA, Shortcuts, Safari JavaScript.
    case script
    /// Shell commands.
    case shell
    case fileRead = "file_read"
    case fileWrite = "file_write"
    /// Launching, activating, hiding and quitting apps.
    case appLifecycle = "app_lifecycle"
    /// Clipboard, calendars, contacts, defaults, URLs.
    case data
}

/// The app an operation is aimed at. Give what is known; the engine fills in the rest from the pid.
public struct PolicyTarget: Codable, Hashable, Sendable {
    public var bundleID: String?
    public var pid: Int32?
    /// The app or process name, for processes without a bundle id.
    public var name: String?
    public var windowID: UInt32?

    public init(bundleID: String? = nil, pid: Int32? = nil, name: String? = nil, windowID: UInt32? = nil) {
        self.bundleID = bundleID; self.pid = pid; self.name = name; self.windowID = windowID
    }

    enum CodingKeys: String, CodingKey {
        case pid, name
        case bundleID = "bundle_id", windowID = "window_id"
    }

    /// A short form for logs and the audit trail.
    public var label: String {
        bundleID ?? name ?? pid.map { "pid \($0)" } ?? "unknown"
    }
}

/// One operation the host is about to perform, as the policy engine sees it.
public struct PolicyRequest: Sendable {
    public var op: String
    public var opClass: OpClass
    public var args: [String: JSONValue]
    public var target: PolicyTarget?
    /// The label of the element acted on: read from the screen, so untrusted; only used to find risks.
    public var elementLabel: String?
    /// `Element.semanticGuard` of the element acted on, so an approval binds to that exact element.
    public var elementGuard: String?
    /// A key chord the operation sends, for shortcuts that quit, close, delete or send.
    public var chord: KeyChord?
    /// Files the operation reads or writes.
    public var paths: [String]
    /// Risks the router knows the operation carries beyond its label and name.
    public var risks: Set<RiskCategory>
    /// Risks the task opted into (`allowed_risks`).
    public var allowedRisks: Set<RiskCategory>
    public var caller: Caller
    /// The action hash of an approval already granted for this request, if any.
    public var approvedActionHash: String?
    /// A risk the caller did not allow waits for a person's approval instead of being refused: set when someone
    /// can answer (the Hench app, a paired phone).
    public var asksForRisks = false
    /// What the action does, in a line, for the person asked to approve it (an email's recipient and subject).
    public var action: String?
    /// What the action does can't be seen beforehand (a shortcut runs whatever it holds): it always waits for a
    /// person's approval, even when it names no risk.
    public var opaque = false

    public init(
        op: String, opClass: OpClass, args: [String: JSONValue] = [:], target: PolicyTarget? = nil, elementLabel: String? = nil,
        elementGuard: String? = nil, chord: KeyChord? = nil, paths: [String] = [], risks: Set<RiskCategory> = [],
        allowedRisks: Set<RiskCategory> = [], caller: Caller = .local, approvedActionHash: String? = nil
    ) {
        self.op = op; self.opClass = opClass; self.args = args; self.target = target; self.elementLabel = elementLabel
        self.elementGuard = elementGuard; self.chord = chord; self.paths = paths; self.risks = risks
        self.allowedRisks = allowedRisks; self.caller = caller; self.approvedActionHash = approvedActionHash
    }

    /// The hash an approval for this exact action must carry.
    public var actionHash: String { ActionHash.of(op: op, args: args, target: target, elementGuard: elementGuard) }
}

/// The policy engine's answer.
public enum PolicyDecision: Hashable, Sendable {
    case allow
    case deny(reason: String, code: HostError.Code)
    /// Allowed only after someone approves this exact action out of band.
    case needsApproval(reason: String, actionHash: String)

    public var isAllowed: Bool { self == .allow }

    /// The name recorded in the audit log.
    public var name: String {
        switch self {
        case .allow: return "allow"
        case .deny: return "deny"
        case .needsApproval: return "needs_approval"
        }
    }

    /// The error to return to a caller when the action cannot go ahead now; nil when allowed.
    public var error: HostError? {
        switch self {
        case .allow: return nil
        case .deny(let reason, let code): return HostError(code, reason)
        case .needsApproval(let reason, let hash): return HostError(.needsApproval, reason, details: ["action_hash": .string(hash)])
        }
    }
}
