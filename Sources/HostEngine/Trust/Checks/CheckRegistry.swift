import Foundation
import HostKit

/// What an evaluator saw. The registry adds timing and redaction to make a `CheckResult`.
public struct CheckOutcome: Sendable {
    public var passed: Bool
    public var observed: JSONValue?
    public var message: String?
    public var channel: ChannelUse?

    public init(passed: Bool, observed: JSONValue? = nil, message: String? = nil, channel: ChannelUse? = nil) {
        self.passed = passed; self.observed = observed; self.message = message; self.channel = channel
    }
}

/// What checks can refer to: earlier steps' outputs and the task's inputs.
public struct CheckContext: Sendable {
    public var stepOutputs: [String: JSONValue]
    public var inputs: ResolvedInputs
    /// The registry running the check, for checks made of checks.
    public let registry: CheckRegistry

    public init(stepOutputs: [String: JSONValue] = [:], inputs: ResolvedInputs = ResolvedInputs(values: [:]), registry: CheckRegistry) {
        self.stepOutputs = stepOutputs; self.inputs = inputs; self.registry = registry
    }

    public var secrets: [String] { inputs.secrets }
}

/// Evaluates one kind of check. `args` have their `$input` and `$step` references resolved.
public protocol CheckEvaluator: Sendable {
    func evaluate(_ check: CheckSpec, args: Arguments, context: CheckContext) async throws -> CheckOutcome
}

/// A check evaluator from a closure.
public struct CheckClosure: CheckEvaluator {
    let body: @Sendable (CheckSpec, Arguments, CheckContext) async throws -> CheckOutcome
    public init(_ body: @escaping @Sendable (CheckSpec, Arguments, CheckContext) async throws -> CheckOutcome) { self.body = body }
    public func evaluate(_ check: CheckSpec, args: Arguments, context: CheckContext) async throws -> CheckOutcome {
        try await body(check, args, context)
    }
}

/// Refuses to read a path, or returns nil to allow it. Content checks report what they read to the caller.
public typealias FileReadGuard = @Sendable (String) -> HostError?

/// Maps check kinds to evaluators. Built-ins need no Mac module; the integrator registers the Mac checks
/// (app_running, element_value…) at startup.
public final class CheckRegistry: @unchecked Sendable {
    private let evaluators = Locked<[String: CheckEvaluator]>([:])
    let readGuard: FileReadGuard
    private let resolver = StepResolver()

    /// `fileReadGuard` keeps content checks out of secret stores; pass the policy engine's file_read rule.
    public init(includeBuiltins: Bool = true, fileReadGuard: @escaping FileReadGuard = CheckRegistry.protectedPathGuard) {
        readGuard = fileReadGuard
        if includeBuiltins { BuiltinChecks.register(in: self) }
    }

    /// Refuses the built-in protected paths that block reads (Keychains, SSH keys).
    public static let protectedPathGuard: FileReadGuard = { path in
        let rules = ProtectedPath.defaults(auditDirectory: HostPaths.audit.path).filter(\.blocksRead)
        guard let rule = rules.first(where: { HostPaths.contains(root: $0.path, path: path) }) else { return nil }
        return HostError(.protectedTarget, "\(path) is protected: \(rule.reason)")
    }

    /// Register (or replace) the evaluator for a kind.
    public func register(_ kind: String, _ evaluator: CheckEvaluator) {
        evaluators.withLock { $0[kind] = evaluator }
    }

    /// Register a closure as the evaluator for `kind`, replacing any earlier one.
    public func register(_ kind: String, _ body: @escaping @Sendable (CheckSpec, Arguments, CheckContext) async throws -> CheckOutcome) {
        register(kind, CheckClosure(body))
    }

    /// Every registered kind, sorted.
    public var kinds: [String] { evaluators.withLock { $0.keys.sorted() } }

    /// Throws `unknown_check` for any kind nobody registered, looking inside all, any and not.
    public func validate(_ checks: [CheckSpec]) throws {
        for check in checks {
            guard evaluators.withLock({ $0[check.kind] }) != nil else { throw unknownKind(check.kind) }
            try validate(BuiltinChecks.nested(check))
        }
    }

    /// Run checks in order; each result stands alone.
    public func runAll(_ checks: [CheckSpec], context: CheckContext, timeout: TimeInterval = 30) async -> [CheckResult] {
        var results: [CheckResult] = []
        for check in checks { results.append(await run(check, context: context, timeout: timeout)) }
        return results
    }

    /// Run one check. Never throws: an unknown kind or a failing evaluator is a failed result saying why.
    public func run(_ check: CheckSpec, context: CheckContext, timeout: TimeInterval = 30) async -> CheckResult {
        await evaluate(check, context: context, timeout: timeout).result
    }

    /// The result, and the error when the check could not be evaluated (as opposed to evaluating false).
    func evaluate(_ check: CheckSpec, context: CheckContext, timeout: TimeInterval = 30) async -> (result: CheckResult, error: HostError?) {
        let start = HostClock.nowMs()
        let secrets = context.secrets
        func finish(_ outcome: CheckOutcome, _ error: HostError?) -> (CheckResult, HostError?) {
            let result = CheckResult(
                check: check, passed: outcome.passed, observed: outcome.observed.map { Redaction.redact($0, secrets: secrets) },
                message: outcome.message.map { Redaction.redact($0, secrets: secrets) }, channel: outcome.channel,
                elapsedMs: HostClock.elapsedMs(since: start)
            )
            return (result, error)
        }
        guard let evaluator = evaluators.withLock({ $0[check.kind] }) else {
            let error = unknownKind(check.kind)
            return finish(CheckOutcome(passed: false, message: error.description), error)
        }
        do {
            let args = try resolver.resolve(check.args, inputs: context.inputs, stepOutputs: context.stepOutputs).args
            let outcome = try await withDeadline(timeout, "Check \(check.kind)") {
                try await evaluator.evaluate(check, args: Arguments(args), context: context)
            }
            return finish(outcome, nil)
        } catch {
            let failure = HostError.from(error)
            return finish(CheckOutcome(passed: false, message: failure.description), failure)
        }
    }

    private func unknownKind(_ kind: String) -> HostError {
        HostError(.unknownCheck, "No check named \(kind); known checks: \(kinds.joined(separator: ", "))")
    }
}
