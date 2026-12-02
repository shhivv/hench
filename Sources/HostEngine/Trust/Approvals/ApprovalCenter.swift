import Foundation
import HostKit

/// Pending approvals for risky actions. An approval names the action's hash, expires, and is checked by a
/// pluggable verifier, so it cannot be forged, replayed onto another action or used late.
public actor ApprovalCenter {
    private let verifier: ApprovalVerifier
    private let defaultTTL: TimeInterval
    private var requests: [String: ApprovalRequest] = [:]
    private var decisions: [String: ApprovalDecision] = [:]
    private var decidedAtMs: [String: Int64] = [:]
    private var waiters = Waiters<String, ApprovalDecision>()
    private let log = HostLog.logger("engine")

    /// How long decided approvals stay readable.
    static let retentionMs: Int64 = 60 * 60 * 1000

    /// Approvals expire after `defaultTTL` seconds unless a request gives its own.
    public init(verifier: ApprovalVerifier = LocalApprovalVerifier(), defaultTTL: TimeInterval = 300) {
        self.verifier = verifier
        self.defaultTTL = defaultTTL
    }

    /// Open an approval for one action. The summary is redacted with the task's secrets.
    public func request(
        taskID: String?, actionHash: String, summary: String, op: String? = nil, target: String? = nil,
        risks: [RiskCategory] = [], secrets: [String] = [], ttl: TimeInterval? = nil, subject: ApprovalSubject? = nil
    ) -> ApprovalRequest {
        prune()
        let ttl = ttl ?? defaultTTL
        let now = HostClock.epochMs()
        let request = ApprovalRequest(
            taskID: taskID, actionHash: actionHash, summary: Redaction.redact(summary, secrets: secrets), op: op, target: target,
            risks: risks, createdAtMs: now, expiresAtMs: now + Int64(ttl * 1000), subject: subject
        )
        requests[request.id] = request
        Task { [weak self] in
            await sleepQuietly(ttl)
            await self?.expire(request.id)
        }
        return request
    }

    /// Approvals nobody has decided yet, oldest first.
    public func pending(taskID: String? = nil) -> [ApprovalRequest] {
        requests.values
            .filter { decisions[$0.id] == nil && (taskID == nil || $0.taskID == taskID) }
            .sorted { $0.createdAtMs < $1.createdAtMs }
    }

    /// The request with this id, pending or recently decided.
    public func get(_ id: String) -> ApprovalRequest? { requests[id] }

    /// The decision, or nil while pending.
    public func decision(for id: String) -> ApprovalDecision? { decisions[id] }

    /// Approve one action. `actionHash` must be the hash the approval was opened for, and the verifier
    /// must accept the signature.
    public func approve(id: String, actionHash: String, signature: String? = nil) async throws {
        let request = try undecided(id)
        guard actionHash == request.actionHash else {
            throw HostError(.approvalMismatch, "This approval is for a different action")
        }
        let genuine = await verifier.verify(request, signature: signature)
        // The actor may have changed while the verifier ran: it could have expired or been decided.
        _ = try undecided(id)
        guard genuine else { throw HostError.permission("The approval could not be verified") }
        decide(id, .approved)
    }

    /// Refuse one action.
    public func deny(id: String) throws {
        _ = try undecided(id)
        decide(id, .denied)
    }

    /// Withdraw an approval because its task stopped.
    public func cancel(id: String) {
        guard requests[id] != nil, decisions[id] == nil else { return }
        decide(id, .cancelled)
    }

    /// Wait until the approval is decided or expires. Throws `timeout` if `timeout` passes first (the approval
    /// stays pending), and `CancellationError` when the waiting task is cancelled.
    public func waitForDecision(id: String, timeout: TimeInterval? = nil) async throws -> ApprovalDecision {
        if let decided = decisions[id] { return decided }
        guard requests[id] != nil else { throw HostError.notFound("No approval \(id)") }
        let token = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ApprovalDecision, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.add(id, token, continuation)
                if let timeout {
                    Task { [weak self] in
                        await sleepQuietly(timeout)
                        await self?.resumeWaiter(id, token, .failure(HostError(.timeout, "No decision on the approval within \(timeout) s")))
                    }
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.resumeWaiter(id, token, .failure(CancellationError())) }
        }
    }

    // MARK: Internals

    private func undecided(_ id: String) throws -> ApprovalRequest {
        guard let request = requests[id] else { throw HostError.notFound("No approval \(id)") }
        if let decided = decisions[id] {
            if decided == .expired { throw HostError(.approvalExpired, "The approval expired") }
            throw HostError(.staleState, "The approval was already \(decided.rawValue)")
        }
        if HostClock.epochMs() >= request.expiresAtMs {
            decide(id, .expired)
            throw HostError(.approvalExpired, "The approval expired")
        }
        return request
    }

    private func decide(_ id: String, _ decision: ApprovalDecision) {
        decisions[id] = decision
        decidedAtMs[id] = HostClock.epochMs()
        log.info("Approval \(id, privacy: .public) \(decision.rawValue, privacy: .public)")
        waiters.resumeAll(id, with: .success(decision))
    }

    /// Called by the request's own timer, so no clock comparison: rounding must not leave it pending.
    private func expire(_ id: String) {
        guard requests[id] != nil, decisions[id] == nil else { return }
        decide(id, .expired)
    }

    private func resumeWaiter(_ id: String, _ token: UUID, _ result: Result<ApprovalDecision, Error>) {
        waiters.resume(id, token, with: result)
    }

    private func prune() {
        let cutoff = HostClock.epochMs() - Self.retentionMs
        for (id, at) in decidedAtMs where at < cutoff {
            requests[id] = nil
            decisions[id] = nil
            decidedAtMs[id] = nil
        }
    }
}
