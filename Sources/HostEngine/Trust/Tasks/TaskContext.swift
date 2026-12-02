import Foundation
import HostKit

/// Everything an executor needs to run one task: the resolved spec, the ledger and audit log, the
/// cancellation token (also tripped by the kill switch), and ways to ask the caller, request approval,
/// check policy, log actions and run checks. Everything it records is redacted with the task's secrets.
public final class TaskContext: @unchecked Sendable {
    public let taskID: String
    /// The spec with inputs resolved: secret values included. Never log or return it.
    public let spec: TaskSpec
    public let inputs: ResolvedInputs
    public let caller: Caller
    public let ledger: Ledger
    public let audit: AuditLog?
    public let traces: TraceRecorder
    public let checks: CheckRegistry
    public let policy: PolicyEngine
    public let cancellation: CancellationToken
    let resolver: StepResolver
    let manager: TaskManager

    struct Journal {
        var actions: [ActionLogEntry] = []
        var checks: [CheckResult] = []
        var outputs: [String: JSONValue] = [:]
        var secrets: Set<String>
    }

    let journal: Locked<Journal>

    init(taskID: String, spec: TaskSpec, inputs: ResolvedInputs, caller: Caller, ledger: Ledger, environment: TaskEnvironment,
         cancellation: CancellationToken, manager: TaskManager) {
        self.taskID = taskID; self.spec = spec; self.inputs = inputs; self.caller = caller; self.ledger = ledger
        self.audit = environment.audit; self.traces = environment.traces; self.checks = environment.checks
        self.policy = environment.policy; self.resolver = environment.resolver
        self.cancellation = cancellation; self.manager = manager
        self.journal = Locked(Journal(secrets: Set(inputs.secrets)))
    }

    // MARK: State

    /// Every secret value known to the task: secret inputs and secret answers.
    public var secrets: [String] { journal.withLock { Array($0.secrets) } }

    /// Outputs recorded so far, by step id.
    public var stepOutputs: [String: JSONValue] { journal.withLock { $0.outputs } }

    /// Actions logged so far, redacted.
    public var actions: [ActionLogEntry] { journal.withLock { $0.actions } }

    /// Checks run so far (step expectations and verification), redacted.
    public var checkResults: [CheckResult] { journal.withLock { $0.checks } }

    /// Treat more values as secret from now on.
    public func addSecrets(_ values: [String]) {
        journal.withLock { $0.secrets.formUnion(values.filter { !$0.isEmpty }) }
    }

    /// Record a step's output so later steps and checks can refer to it as `{"$step": id}`.
    public func setOutput(_ value: JSONValue, forStep id: String) {
        journal.withLock { $0.outputs[id] = value }
    }

    /// The step's arguments with `$input` and `$step` references replaced.
    public func resolveArgs(_ step: StepSpec) throws -> ResolvedArgs {
        try resolver.resolve(step.args, inputs: inputs, stepOutputs: stepOutputs)
    }

    /// Text or JSON with the task's secrets replaced: for anything returned to the planner, observations included.
    public func redact(_ value: JSONValue) -> JSONValue { Redaction.redact(value, secrets: secrets) }
    /// `text` with this task's secrets replaced.
    public func redact(_ text: String) -> String { Redaction.redact(text, secrets: secrets) }

    // MARK: Acting

    /// Throws if the task was cancelled, killed or timed out.
    public func checkCancelled() throws { try cancellation.check() }

    /// Call before each action: throws when stopped or out of `max_actions`; returns the action's index.
    public func beginAction() throws -> Int {
        try checkCancelled()
        let count = journal.withLock { $0.actions.count }
        guard count < spec.maxActions else {
            throw HostError(.actionLimit, "The task used all \(spec.maxActions) of its actions")
        }
        return count
    }

    /// Check policy for one operation with the task's caller and allowed risks. Throws on a denial; when the
    /// action needs approval, asks for it (NEEDS_APPROVAL) and returns only once it is approved.
    public func authorize(_ request: PolicyRequest) async throws {
        var request = request
        request.caller = caller
        request.allowedRisks = Set(spec.allowedRisks)
        let target = request.target.map { policy.resolvedTarget($0).label }
        switch policy.evaluate(request) {
        case .allow:
            return
        case .deny(let reason, let code):
            auditEvent(op: request.op, target: target, decision: "deny", status: "refused", errorCode: code.rawValue)
            throw HostError(code, reason)
        case .needsApproval(let reason, let hash):
            let risks = policy.risks(of: request).map(\.rawValue).sorted()
            var summary = "\(reason): \(request.op) in \(target ?? "the system")"
            if let label = request.elementLabel {
                // Screen text is untrusted; the approver is told where it came from.
                summary += " (control labelled on screen: \"\(label.prefix(80))\")"
            }
            let approved = try await requestApproval(summary: summary, actionHash: hash, op: request.op, target: target,
                                                     risks: risks.compactMap(RiskCategory.init(rawValue:)))
            guard approved else {
                auditEvent(op: request.op, target: target, decision: "denied", status: "refused", errorCode: HostError.Code.policyDenied.rawValue)
                throw HostError(.policyDenied, "The action was not approved")
            }
            request.approvedActionHash = hash
            // Evaluate again: the approval binds to this exact action, and nothing else may have changed.
            if let error = policy.evaluate(request).error { throw error }
        }
    }

    /// Record an action the task took. Arguments, summary and error text are redacted; the action also goes
    /// to the audit log and the task's event stream.
    public func log(_ action: ActionLogEntry, target: String? = nil, decision: String? = nil) {
        let secrets = self.secrets
        var entry = action
        entry.args = Redaction.redact(entry.args, secrets: secrets)
        entry.summary = entry.summary.map { Redaction.redact($0, secrets: secrets) }
        if var error = entry.error {
            error.message = Redaction.redact(error.message, secrets: secrets)
            error.details = error.details.map { Redaction.redact(.object($0), secrets: secrets).objectValue ?? [:] }
            entry.error = error
        }
        journal.withLock { $0.actions.append(entry) }
        auditEvent(op: entry.op, target: target, decision: decision, channel: entry.channel?.auditName, status: entry.status,
                   errorCode: entry.error?.code.rawValue, detail: ["index": .number(Double(entry.index)), "step_id": entry.stepID.map(JSONValue.string) ?? .null])
        let detail = (try? JSONValue.encode(TaskReport.Action(entry))) ?? .null
        manager.broadcaster.publish(TaskEvent(taskID: taskID, kind: .action, status: .running, detail: detail))
    }

    /// Run checks with the task's step outputs and secrets; results are kept as evidence.
    public func runChecks(_ specs: [CheckSpec]) async -> [CheckResult] {
        var inputs = self.inputs
        inputs.secrets = secrets
        let context = CheckContext(stepOutputs: stepOutputs, inputs: inputs, registry: checks)
        let results = await checks.runAll(specs, context: context)
        journal.withLock { $0.checks.append(contentsOf: results) }
        return results
    }

    /// Record a training trace step (only when traces are on).
    public func trace(_ step: TraceStep) {
        traces.record(step, secrets: secrets)
    }

    // MARK: Waiting on people

    /// Ask the caller for values (NEEDS_INPUT) and wait. Answers to `secretFields` are treated as secrets.
    public func ask(_ prompt: String, fields: [String], secretFields: [String] = [], timeout: TimeInterval? = nil) async throws -> [String: JSONValue] {
        try checkCancelled()
        let question = TaskQuestion(prompt: redact(prompt), fields: fields, secretFields: secretFields)
        return try await manager.ask(taskID, question, timeout: timeout)
    }

    /// Ask for out-of-band approval of one action (NEEDS_APPROVAL) and wait. True only when approved.
    public func requestApproval(summary: String, actionHash: String, op: String? = nil, target: String? = nil,
                                risks: [RiskCategory] = []) async throws -> Bool {
        try checkCancelled()
        return try await manager.requestApproval(taskID, summary: summary, actionHash: actionHash, op: op, target: target, risks: risks)
    }

    func auditEvent(op: String, target: String? = nil, decision: String? = nil, channel: String? = nil, status: String? = nil,
                    errorCode: String? = nil, detail: JSONValue? = nil) {
        guard let audit else { return }
        do {
            try audit.append(AuditEvent(task: taskID, caller: caller.description, op: op, target: target, decision: decision, channel: channel,
                                        status: status, errorCode: errorCode, detail: detail), secrets: secrets)
        } catch {
            HostLog.logger("engine").error("Audit record for \(self.taskID, privacy: .public) not written: \(String(describing: error), privacy: .public)")
        }
    }
}
