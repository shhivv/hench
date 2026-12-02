import Foundation
import HostKit

/// Runs tasks: a state machine over `TaskStatus`, at most `MaxConcurrentTasks` at once, each with a ledger,
/// audit records, verification of the end state and cleanup. Execution itself is the integrator's `TaskExecutor`.
public actor TaskManager {
    let env: TaskEnvironment
    let executor: TaskExecutor
    let store: TaskStore
    nonisolated let broadcaster = EventBroadcaster<TaskEvent>()
    let log = HostLog.logger("engine")

    var records: [String: TaskRecord] = [:]
    /// Full specs (secret values included), only in memory and only until the task ends.
    var specs: [String: TaskSpec] = [:]
    var contexts: [String: TaskContext] = [:]
    var tokens: [String: CancellationToken] = [:]
    var handles: [String: Task<Void, Never>] = [:]
    var queue: [String] = []
    var active: Set<String> = []
    /// Tasks running cleanup: no longer cancellable.
    var finishing: Set<String> = []
    var approvalIDs: [String: String] = [:]
    var inputWaiters = Waiters<String, [String: JSONValue]>()
    var changeWaiters = Waiters<String, TaskReport>()
    var terminalWaiters = Waiters<String, TaskReport>()
    var activityObservers: [@Sendable (Int) -> Void] = []

    /// Loads persisted records. Tasks that were running when the host stopped are marked failed; their
    /// ledgers are cleaned up by `recoverUnfinishedLedgers()` once undo executors are registered.
    public init(environment: TaskEnvironment, executor: TaskExecutor) {
        let store = TaskStore(root: environment.storeRoot)
        var loaded: [String: TaskRecord] = [:]
        for var record in store.loadAll() {
            if !record.status.isTerminal {
                let was = record.status.rawValue
                try? record.move(to: .failed)
                record.error = HostError(.internalError, "The host stopped while this task was \(was)")
                record.question = nil
                record.approval = nil
                store.save(record, secrets: [])
            }
            loaded[record.id] = record
        }
        self.env = environment
        self.executor = executor
        self.store = store
        self.records = loaded
    }

    // MARK: Public API

    /// Every task event from now on. Each access is a new subscription.
    public nonisolated var events: AsyncStream<TaskEvent> { broadcaster.subscribe() }

    /// Validate and queue a task; it starts at once if a slot is free.
    public func create(spec: TaskSpec, caller: Caller) throws -> TaskRecord {
        purgeExpired()
        var problems = spec.problems() + StepResolver.problems(in: spec)
        do { try env.checks.validate(spec.verification + spec.steps.flatMap(\.expect)) } catch {
            problems.append(HostError.from(error).message)
        }
        guard problems.isEmpty else { throw HostError.invalidArguments(problems.joined(separator: "; ")) }
        guard queue.count < env.maxQueued else { throw HostError(.busy, "\(queue.count) tasks are already waiting") }
        let id = "task-" + UUID().uuidString.lowercased()
        records[id] = TaskRecord(id: id, spec: spec, caller: caller)
        specs[id] = spec
        queue.append(id)
        save(id)
        audit(id, op: "task_create", status: TaskStatus.queued.rawValue, detail: ["goal": .string(spec.goal)], secrets: spec.secretInputs.compactMap { spec.inputs[$0]?.stringValue })
        broadcaster.publish(TaskEvent(taskID: id, kind: .created, status: .queued))
        schedule()
        return records[id]!
    }

    /// The task's report: status, timings, evidence and what it is waiting for.
    public func get(_ id: String) throws -> TaskReport {
        report(try record(id))
    }

    /// Tasks matching the filter, newest first.
    public func list(_ filter: TaskFilter = TaskFilter()) -> [TaskSummary] {
        purgeExpired()
        let matching = records.values
            .filter { filter.statuses?.contains($0.status) ?? true }
            .filter { filter.caller == nil || $0.caller.kind == filter.caller }
            .sorted { $0.createdAtMs != $1.createdAtMs ? $0.createdAtMs > $1.createdAtMs : $0.id > $1.id }
            .map(\.summary)
        return filter.limit.map { Array(matching.prefix($0)) } ?? matching
    }

    /// Cancel a task. A queued task ends at once; a running one stops at its next check, then cleans up.
    @discardableResult
    public func cancel(_ id: String) throws -> TaskReport {
        let record = try record(id)
        if record.status == .queued {
            end(queued: id, HostError(.cancelled, "Cancelled before it started"))
        } else if record.status.isActive {
            stop(id, HostError(.cancelled, "Cancelled by the caller"))
        }
        return try get(id)
    }

    /// Stop every queued and running task, as the kill switch does. Returns the ids stopped.
    @discardableResult
    public func killAll(_ reason: HostError = HostError(.killed, "Stopped by the kill switch")) -> [String] {
        let queued = queue
        for id in queued { end(queued: id, reason) }
        let running = active.subtracting(finishing).sorted()
        for id in running { stop(id, reason) }
        return queued + running
    }

    /// How many tasks are running or waiting on a person.
    public var activeCount: Int { active.count }

    /// Be told whenever the number of active tasks changes (the kill switch arms only while tasks run).
    public func onActiveCountChange(_ observer: @escaping @Sendable (Int) -> Void) {
        activityObservers.append(observer)
        observer(active.count)
    }

    // MARK: Lifecycle

    func record(_ id: String) throws -> TaskRecord {
        guard let record = records[id] else { throw HostError.notFound("No task \(id)") }
        return record
    }

    func schedule() {
        while active.count < env.config.maxConcurrentTasks, !queue.isEmpty {
            start(queue.removeFirst())
        }
    }

    private func start(_ id: String) {
        guard let spec = specs[id], let caller = records[id]?.caller else { return }
        let token = CancellationToken()
        tokens[id] = token
        active.insert(id)
        notifyActivity()
        transition(id, to: .running)
        audit(id, op: "task_start", status: TaskStatus.running.rawValue)
        let env = self.env, executor = self.executor
        handles[id] = Task.detached { [weak self] in
            var context: TaskContext?
            let result: Result<TaskOutcome, Error> = await Result {
                let inputs = try env.resolver.resolveInputs(spec.inputs, secretInputs: spec.secretInputs)
                var resolved = spec
                resolved.inputs = inputs.values
                let ledger = try Ledger.begin(taskID: id, root: env.ledgerRoot)
                guard let self else { throw CancellationError() }
                let made = TaskContext(taskID: id, spec: resolved, inputs: inputs, caller: caller, ledger: ledger,
                                       environment: env, cancellation: token, manager: self)
                context = made
                await self.attach(id, made)
                try token.check()
                return try await executor.run(made)
            }
            await self?.finish(id, result, context)
        }
        Task { [weak self] in
            await sleepQuietly(spec.timeoutS)
            await self?.timeOut(id, after: spec.timeoutS)
        }
    }

    private func attach(_ id: String, _ context: TaskContext) {
        contexts[id] = context
    }

    private func timeOut(_ id: String, after seconds: Double) {
        guard active.contains(id) else { return }
        stop(id, HostError(.timeout, "The task did not finish within \(seconds) s"))
    }

    /// Trip a running task's token and wake whatever it waits on. Cleanup still runs.
    func stop(_ id: String, _ reason: HostError) {
        guard active.contains(id), !finishing.contains(id) else { return }
        tokens[id]?.cancel(reason)
        handles[id]?.cancel()
        inputWaiters.resumeAll(id, with: .failure(reason))
        if let approvalID = approvalIDs[id] {
            let approvals = env.approvals
            Task { await approvals.cancel(id: approvalID) }
        }
    }

    private func end(queued id: String, _ reason: HostError) {
        queue.removeAll { $0 == id }
        records[id]?.error = reason
        transition(id, to: .cancelled)
        audit(id, op: "task_finish", status: TaskStatus.cancelled.rawValue, errorCode: reason.code.rawValue)
        specs[id] = nil
    }

    /// Settle the status, verify the end state, clean up, keep the evidence, then free the slot.
    private func finish(_ id: String, _ result: Result<TaskOutcome, Error>, _ context: TaskContext?) async {
        guard records[id] != nil, let spec = specs[id] else { return }
        finishing.insert(id)
        var (status, error, output) = Self.settle(result, stoppedBy: tokens[id]?.reason)
        if status == .complete, let context, !spec.dryRun, !spec.verification.isEmpty {
            let results = await context.runChecks(spec.verification)
            let failed = results.filter { !$0.passed }.count
            if failed > 0 {
                status = .failed
                error = HostError(.checkFailed, "\(failed) of \(results.count) verification checks did not pass")
            }
        }
        var outcomes: [CleanupOutcome] = []
        if let context {
            outcomes = await context.ledger.runCleanup(mode: spec.cleanup, registry: env.undo, entryTimeout: env.cleanupEntryTimeout)
        }
        let secrets = context?.secrets ?? []
        if var record = records[id] {
            if let context {
                record.actions = context.actions
                record.checks = context.checkResults
                record.ledger = context.ledger.entries
            }
            record.cleanup = outcomes
            record.result = output.map { Redaction.redact($0, secrets: secrets) }
            record.error = error.map { HostError($0.code, Redaction.redact($0.message, secrets: secrets)) }
            record.question = nil
            record.approval = nil
            records[id] = record
        }
        transition(id, to: status, secrets: secrets)
        let failedUndos = outcomes.filter { $0.status == .failed }.count
        audit(id, op: "task_finish", status: status.rawValue, errorCode: error?.code.rawValue,
              detail: ["actions": .number(Double(context?.actions.count ?? 0)), "cleanup_failed": .number(Double(failedUndos))], secrets: secrets)
        active.remove(id)
        finishing.remove(id)
        contexts[id] = nil
        tokens[id] = nil
        handles[id] = nil
        specs[id] = nil
        approvalIDs[id] = nil
        notifyActivity()
        schedule()
    }

    /// The final status from the executor's result; a tripped token wins (timeouts fail, the rest cancel).
    static func settle(_ result: Result<TaskOutcome, Error>, stoppedBy reason: HostError?) -> (TaskStatus, HostError?, JSONValue?) {
        if let reason { return (reason.code == .timeout ? .failed : .cancelled, reason, nil) }
        switch result {
        case .success(let outcome):
            guard [.complete, .blocked, .failed].contains(outcome.status) else {
                return (.failed, .internalError("The executor ended with \(outcome.status.rawValue)"), outcome.result)
            }
            return (outcome.status, outcome.error, outcome.result)
        case .failure(let failure):
            let error = HostError.from(failure)
            return (status(for: error), error, nil)
        }
    }

    /// Refusals block a task (someone must change something); other errors fail it.
    static func status(for error: HostError) -> TaskStatus {
        switch error.code {
        case .cancelled, .killed: return .cancelled
        case .policyDenied, .protectedTarget, .riskNotAllowed, .needsApproval, .permissionDenied, .consentRequired: return .blocked
        default: return .failed
        }
    }

    // MARK: Status changes

    /// Move a task to `status`, persist it and wake waiters. Illegal moves are refused and logged.
    @discardableResult
    func transition(_ id: String, to status: TaskStatus, secrets: [String]? = nil) -> Bool {
        guard var record = records[id] else { return false }
        do { try record.move(to: status) } catch {
            log.fault("Task \(id, privacy: .public): \(HostError.from(error).message, privacy: .public)")
            return false
        }
        records[id] = record
        store.save(record, secrets: secrets ?? contexts[id]?.secrets ?? [])
        let report = report(record)
        broadcaster.publish(TaskEvent(taskID: id, kind: .status, status: status))
        changeWaiters.resumeAll(id, with: .success(report))
        if status.isTerminal { terminalWaiters.resumeAll(id, with: .success(report)) }
        return true
    }

    func save(_ id: String) {
        guard let record = records[id] else { return }
        store.save(record, secrets: contexts[id]?.secrets ?? [])
    }

    /// The report, with live evidence for a running task.
    func report(_ record: TaskRecord) -> TaskReport {
        var record = record
        if let context = contexts[record.id], !record.status.isTerminal {
            record.actions = context.actions
            record.checks = context.checkResults
            record.ledger = context.ledger.entries
        }
        var latest: [String: CleanupOutcome.Status] = [:]
        for outcome in record.cleanup { latest[outcome.entryID] = outcome.status }
        let undoable = record.status.isTerminal
            ? record.ledger.filter { $0.reversible && latest[$0.id] != .done }.map(\.id)
            : []
        return TaskReport(record, undoable: undoable)
    }

    private func notifyActivity() {
        let count = active.count
        for observer in activityObservers { observer(count) }
    }

    func audit(_ id: String, op: String, decision: String? = nil, status: String? = nil, errorCode: String? = nil,
               detail: JSONValue? = nil, secrets: [String]? = nil) {
        guard let audit = env.audit else { return }
        let record = records[id]
        do {
            try audit.append(AuditEvent(task: id, caller: record?.caller.description, op: op, target: record?.spec.app, decision: decision,
                                        status: status, errorCode: errorCode, detail: detail),
                             secrets: secrets ?? contexts[id]?.secrets ?? [])
        } catch {
            log.error("Audit record for \(id, privacy: .public) not written: \(String(describing: error), privacy: .public)")
        }
    }
}
