import Foundation
import HostKit

/// What an operation runs with: who asked, where to record changes, and the policy gate.
/// Inside a task it wraps the task's context (approvals become NEEDS_APPROVAL, actions are logged
/// as evidence); for a direct tool call it carries the session's ledger and asks for approval out of band.
public final class OperationContext: @unchecked Sendable {
    public let caller: Caller
    /// The task id, or "session-<id>" for direct calls: names per-run storage such as file backups.
    public let scope: String
    public let ledger: LedgerRecorder
    public let task: TaskContext?
    public let allowedRisks: Set<RiskCategory>
    private let policy: PolicyEngine
    private let approvals: ApprovalCenter?
    private let approvalTimeout: TimeInterval
    /// Risks not allowed wait for a person instead of being refused (see `PolicyRequest.asksForRisks`).
    private let asksForRisks: Bool
    private let cancelled: @Sendable () -> Bool

    public init(
        caller: Caller, scope: String, ledger: LedgerRecorder, task: TaskContext? = nil, allowedRisks: Set<RiskCategory> = [],
        policy: PolicyEngine, approvals: ApprovalCenter? = nil, approvalTimeout: TimeInterval = 120, asksForRisks: Bool = false,
        cancelled: @escaping @Sendable () -> Bool = { false }
    ) {
        self.caller = caller; self.scope = scope; self.ledger = ledger; self.task = task; self.allowedRisks = allowedRisks
        self.policy = policy; self.approvals = approvals; self.approvalTimeout = approvalTimeout; self.asksForRisks = asksForRisks
        self.cancelled = cancelled
    }

    /// A context for one step of a task.
    public static func forTask(_ task: TaskContext, policy: PolicyEngine) -> OperationContext {
        OperationContext(caller: task.caller, scope: task.taskID, ledger: task.ledger, task: task, allowedRisks: Set(task.spec.allowedRisks),
                         policy: policy, cancelled: { task.cancellation.isCancelled })
    }

    public var isCancelled: Bool { cancelled() || Task.isCancelled }

    public func checkCancelled() throws {
        if let task { try task.checkCancelled() }
        if isCancelled { throw HostError(.cancelled, "Cancelled") }
    }

    /// Ask policy before acting. Throws on a denial. When the action needs approval, waits for it: inside a task
    /// through NEEDS_APPROVAL, otherwise through the approval center (approved in the app or on the phone).
    public func authorize(_ request: PolicyRequest) async throws {
        if let task {
            try await task.authorize(request)
            return
        }
        var request = request
        request.caller = caller
        request.allowedRisks.formUnion(allowedRisks)
        // Only ask when someone can answer; otherwise the risk is refused as before.
        request.asksForRisks = asksForRisks && approvals != nil
        switch policy.evaluate(request) {
        case .allow:
            return
        case .deny(let reason, let code):
            throw HostError(code, reason)
        case .needsApproval(let reason, let hash):
            guard let approvals else {
                throw HostError(.needsApproval, reason, details: ["action_hash": .string(hash)])
            }
            let resolved = request.target.map { policy.resolvedTarget($0) }
            let target = resolved?.label
            var summary = "\(reason): \(request.op) in \(target ?? "the system")"
            if let label = request.elementLabel { summary += " (control labelled on screen: \"\(label.prefix(80))\")" }
            if let action = request.action { summary += " (\(action.prefix(160)))" }
            let subject = ApprovalSubject(appName: resolved?.name, bundleID: resolved?.bundleID, pid: resolved?.pid,
                                          windowID: resolved?.windowID, control: request.elementLabel.map { String($0.prefix(80)) },
                                          chord: request.chord?.description, action: request.action.map { String($0.prefix(300)) })
            let pending = await approvals.request(taskID: nil, actionHash: hash, summary: summary, op: request.op, target: target,
                                                  risks: Array(policy.risks(of: request)).sorted { $0.rawValue < $1.rawValue },
                                                  ttl: approvalTimeout, subject: subject)
            let decision: ApprovalDecision
            do {
                decision = try await approvals.waitForDecision(id: pending.id, timeout: approvalTimeout)
            } catch {
                // Nobody may approve an action that is no longer waiting: the caller gave up or time ran out.
                await approvals.cancel(id: pending.id)
                throw error
            }
            guard decision == .approved else {
                throw HostError(.policyDenied, decision == .expired ? "Nobody approved the action in time" : "The action was not approved")
            }
            request.approvedActionHash = hash
            if let error = policy.evaluate(request).error { throw error }
        }
    }

    /// Redact the task's secrets from a value about to leave the host.
    public func redact(_ value: JSONValue) -> JSONValue { task?.redact(value) ?? value }
}
