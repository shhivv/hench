import Foundation
import HostKit

/// Questions, approvals and waiting for status changes.
extension TaskManager {
    /// Answer a waiting task: input values for NEEDS_INPUT, or a decision for NEEDS_APPROVAL. The caller that
    /// started a task cannot approve its actions: approval must come out of band.
    public func respond(_ id: String, _ response: TaskResponse, from responder: Caller) async throws -> TaskReport {
        let record = try record(id)
        switch response {
        case .input(let values):
            guard record.status == .needsInput, let question = record.question else {
                throw HostError(.staleState, "Task \(id) is not waiting for input")
            }
            let missing = question.fields.filter { values[$0] == nil }
            guard missing.isEmpty else { throw HostError.invalidArguments("Missing answers: \(missing.joined(separator: ", "))") }
            contexts[id]?.addSecrets(question.secretFields.flatMap { values[$0].map(StepResolver.strings) ?? [] })
            records[id]?.question = nil
            transition(id, to: .running)
            audit(id, op: "task_input", status: "answered", detail: ["fields": .array(values.keys.sorted().map(JSONValue.string))])
            inputWaiters.resumeAll(id, with: .success(values))
        case .approval(let approve, let actionHash, let signature):
            guard record.status == .needsApproval, let approvalID = approvalIDs[id] else {
                throw HostError(.staleState, "Task \(id) is not waiting for approval")
            }
            guard responder != record.caller else {
                throw HostError.permission("The caller that started a task cannot approve its actions")
            }
            if approve {
                guard let actionHash else { throw HostError.invalidArguments("Approving needs the action_hash shown with the approval") }
                try await env.approvals.approve(id: approvalID, actionHash: actionHash, signature: signature)
            } else {
                try await env.approvals.deny(id: approvalID)
            }
            // The waiting step resumes on its own; reflect the decision now so this reply is current.
            if records[id]?.status == .needsApproval { resumeAfterApproval(id) }
        }
        return try get(id)
    }

    /// Wait until the task's status changes (from `since`, or from now) or it finishes. On timeout the current
    /// report comes back; cancelling the waiting task throws `CancellationError`.
    public func wait(_ id: String, until condition: TaskWaitCondition = .terminal, since: TaskStatus? = nil,
                     timeout: TimeInterval) async throws -> TaskReport {
        let current = try get(id)
        if current.status.isTerminal { return current }
        if condition == .statusChange, let since, since != current.status { return current }
        let token = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TaskReport, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                switch condition {
                case .statusChange: changeWaiters.add(id, token, continuation)
                case .terminal: terminalWaiters.add(id, token, continuation)
                }
                Task { [weak self] in
                    await sleepQuietly(timeout)
                    await self?.endWait(id, token, condition, nil)
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.endWait(id, token, condition, CancellationError()) }
        }
    }

    private func endWait(_ id: String, _ token: UUID, _ condition: TaskWaitCondition, _ error: Error?) {
        let result: Result<TaskReport, Error>
        if let error { result = .failure(error) } else if let report = try? get(id) { result = .success(report) } else {
            result = .failure(HostError.notFound("No task \(id)"))
        }
        switch condition {
        case .statusChange: changeWaiters.resume(id, token, with: result)
        case .terminal: terminalWaiters.resume(id, token, with: result)
        }
    }

    // MARK: Called by TaskContext

    func ask(_ id: String, _ question: TaskQuestion, timeout: TimeInterval?) async throws -> [String: JSONValue] {
        guard records[id]?.status == .running else { throw HostError(.staleState, "Task \(id) is not running") }
        records[id]?.question = question
        transition(id, to: .needsInput)
        broadcaster.publish(TaskEvent(taskID: id, kind: .question, status: .needsInput, detail: try? JSONValue.encode(question)))
        audit(id, op: "task_question", status: "waiting", detail: ["fields": .array(question.fields.map(JSONValue.string))])
        let token = UUID()
        do {
            let values = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: JSONValue], Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    inputWaiters.add(id, token, continuation)
                    if let timeout {
                        Task { [weak self] in
                            await sleepQuietly(timeout)
                            await self?.resumeInput(id, token, .failure(HostError(.timeout, "No answer within \(timeout) s")))
                        }
                    }
                }
            } onCancel: {
                Task { [weak self] in await self?.resumeInput(id, token, .failure(CancellationError())) }
            }
            return values
        } catch {
            // A timed-out question hands control back to the step; a stopped task stays put for finish().
            if tokens[id]?.isCancelled != true, records[id]?.status == .needsInput {
                records[id]?.question = nil
                transition(id, to: .running)
            }
            throw error
        }
    }

    private func resumeInput(_ id: String, _ token: UUID, _ result: Result<[String: JSONValue], Error>) {
        inputWaiters.resume(id, token, with: result)
    }

    func requestApproval(_ id: String, summary: String, actionHash: String, op: String?, target: String?,
                         risks: [RiskCategory]) async throws -> Bool {
        guard records[id]?.status == .running else { throw HostError(.staleState, "Task \(id) is not running") }
        let approvals = env.approvals
        let approval = await approvals.request(taskID: id, actionHash: actionHash, summary: summary, op: op, target: target,
                                               risks: risks, secrets: contexts[id]?.secrets ?? [])
        // The task may have been stopped while the approval was being opened.
        if let reason = tokens[id]?.reason {
            await approvals.cancel(id: approval.id)
            throw reason
        }
        records[id]?.approval = approval
        approvalIDs[id] = approval.id
        transition(id, to: .needsApproval)
        broadcaster.publish(TaskEvent(taskID: id, kind: .approval, status: .needsApproval, detail: try? JSONValue.encode(approval)))
        audit(id, op: op ?? "approval", decision: "needs_approval", status: "waiting",
              detail: ["approval_id": .string(approval.id), "action_hash": .string(actionHash)])
        let decision: ApprovalDecision
        do {
            decision = try await approvals.waitForDecision(id: approval.id)
        } catch {
            await approvals.cancel(id: approval.id)
            if records[id]?.approval?.id == approval.id {
                records[id]?.approval = nil
                approvalIDs[id] = nil
            }
            throw error
        }
        if records[id]?.status == .needsApproval, tokens[id]?.isCancelled != true { resumeAfterApproval(id) }
        audit(id, op: op ?? "approval", decision: decision.rawValue, status: "decided",
              detail: ["approval_id": .string(approval.id), "action_hash": .string(actionHash)])
        return decision == .approved
    }

    private func resumeAfterApproval(_ id: String) {
        records[id]?.approval = nil
        approvalIDs[id] = nil
        transition(id, to: .running)
    }
}
