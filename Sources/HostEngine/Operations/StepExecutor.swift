import Foundation
import HostKit

/// Runs a task's steps through the operation registry: each step's references are resolved, it is
/// authorized by the operation itself (with the task's allowed risks and approvals), logged as evidence,
/// and checked against its `expect` before the next one starts. The task manager then runs the task's
/// verification and cleanup.
///
/// The host plans nothing: a task without steps is BLOCKED and says so, until a planner (a model on the
/// Mac, or the caller) supplies them.
public struct StepExecutor: TaskExecutor {
    /// The user's front app and window, and a saved clipboard, at the start of a task: what cleanup restores.
    public typealias StartState = @Sendable () -> (focusPID: Int32?, focusWindowID: UInt32?, clipboardArchive: String?)

    private let registry: OperationRegistry
    private let startState: StartState
    /// Steps that need the screen are refused at once while it is locked.
    private let screen: ScreenLockSource?

    public init(registry: OperationRegistry, startState: @escaping StartState = { (nil, nil, nil) }, screen: ScreenLockSource? = nil) {
        self.registry = registry
        self.startState = startState
        self.screen = screen
    }

    public func run(_ context: TaskContext) async throws -> TaskOutcome {
        let start = startState()
        context.ledger.recordStartState(focusPID: start.focusPID, focusWindowID: start.focusWindowID, clipboardArchive: start.clipboardArchive)
        guard !context.spec.steps.isEmpty else {
            return .blocked(HostError(.unsupportedAction, "The task has no steps. The host runs planned steps; it does not plan them."))
        }
        if context.spec.dryRun { return .complete(dryRun(context.spec)) }

        var completed = 0
        for (position, step) in context.spec.steps.enumerated() {
            try context.checkCancelled()
            let label = step.id ?? "\(position + 1) (\(step.op))"
            guard let operation = registry.operation(named: step.op) else {
                throw HostError(.unknownTool, "Step \(label) names \(step.op), which the host does not offer")
            }
            if try await runStep(step, label: label, operation: operation, context: context) { completed += 1 }
        }
        return .complete(["steps_run": .number(Double(completed)), "steps": .number(Double(context.spec.steps.count))])
    }

    /// Run one step. True when it ran and met its expectations; false when it failed and `on_failure` let the task go on.
    private func runStep(_ step: StepSpec, label: String, operation: HostOperation, context: TaskContext) async throws -> Bool {
        let resolved = try context.resolveArgs(step)
        context.addSecrets(resolved.secrets)
        let index = try context.beginAction()
        let operationContext = OperationContext.forTask(context, policy: context.policy)
        let startedAtMs = HostClock.epochMs()
        let started = HostClock.nowMs()
        do {
            if let screen { try operation.checkScreen(screen) }
            let result = try await operation.handler(Arguments(resolved.args), operationContext)
            if let id = step.id { context.setOutput(result.structured, forStep: id) }
            context.log(ActionLogEntry(
                index: index, stepID: step.id, op: step.op, args: .object(resolved.args), channel: result.channel, status: result.status,
                startedAtMs: startedAtMs, elapsedMs: HostClock.elapsedMs(since: started), summary: result.summary ?? ResultSummary.of(result.structured)
            ))
        } catch {
            let failure = HostError.from(error)
            context.log(ActionLogEntry(
                index: index, stepID: step.id, op: step.op, args: .object(resolved.args), channel: nil, status: "failed", error: failure,
                startedAtMs: startedAtMs, elapsedMs: HostClock.elapsedMs(since: started)
            ))
            if [.cancelled, .killed].contains(failure.code) || context.cancellation.isCancelled { throw failure }
            return try await handleFailure(step, label: label, error: failure, context: context)
        }

        guard !step.expect.isEmpty else { return true }
        let results = await context.runChecks(step.expect)
        guard let failed = results.first(where: { !$0.passed }) else { return true }
        let reason = failed.check.description ?? failed.message ?? failed.check.kind
        return try await handleFailure(step, label: label, error: HostError(.checkFailed, "Step \(label) did not reach its expected state: \(reason)"), context: context)
    }

    private func handleFailure(_ step: StepSpec, label: String, error: HostError, context: TaskContext) async throws -> Bool {
        switch step.onFailure {
        case .stop:
            throw error
        case .continue:
            return false
        case .ask:
            let answer = try await context.ask("Step \(label) failed: \(error.message). Go on with the next step?", fields: ["continue"])
            guard answer["continue"]?.boolValue == true || answer["continue"]?.stringValue?.lowercased() == "yes" else { throw error }
            return false
        }
    }

    private func dryRun(_ spec: TaskSpec) -> JSONValue {
        let steps: [JSONValue] = spec.steps.map { step in
            let known = registry.operation(named: step.op)
            return ["op": .string(step.op), "id": step.id.map(JSONValue.string) ?? .null, "known": .bool(known != nil),
                    "class": known.map { .string($0.spec.opClass.rawValue) } ?? .null]
        }
        return ["dry_run": true, "steps": .array(steps)]
    }
}

/// A short form of a result for the action log: scalars kept, long text cut, arrays counted.
enum ResultSummary {
    static func of(_ value: JSONValue, depth: Int = 0) -> JSONValue {
        switch value {
        case .string(let text): return .string(text.count > 200 ? String(text.prefix(200)) + "…" : text)
        case .array(let items): return depth == 0 ? .array(items.prefix(5).map { of($0, depth: depth + 1) }) : ["count": .number(Double(items.count))]
        case .object(let object):
            guard depth < 2 else { return ["keys": .number(Double(object.count))] }
            var summary: [String: JSONValue] = [:]
            for (key, item) in object {
                if case .array(let items) = item, items.count > 5 { summary[key] = ["count": .number(Double(items.count))] }
                else { summary[key] = of(item, depth: depth + 1) }
            }
            return .object(summary)
        default: return value
        }
    }
}
