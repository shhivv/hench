import Foundation
import HostKit

/// Checks that need no Mac module: logic over other checks, step outputs and files.
enum BuiltinChecks {
    static func register(in registry: CheckRegistry) {
        registry.register("all", CheckClosure { check, args, context in try await combine(check, args, context, needAll: true) })
        registry.register("any", CheckClosure { check, args, context in try await combine(check, args, context, needAll: false) })
        registry.register("not", CheckClosure(negate))
        registry.register("equals", CheckClosure(equals))
        FileChecks.register(in: registry)
    }

    /// The checks inside all, any and not, for validation.
    static func nested(_ check: CheckSpec) throws -> [CheckSpec] {
        switch check.kind {
        case "all", "any": return try subchecks(Arguments(check.args))
        case "not": return [try subcheck(Arguments(check.args))]
        default: return []
        }
    }

    private static func subchecks(_ args: Arguments) throws -> [CheckSpec] {
        guard let array = args["checks"]?.arrayValue, !array.isEmpty else {
            throw HostError.invalidArguments("checks must be a non-empty array of checks")
        }
        return try array.map { try decode($0) }
    }

    private static func subcheck(_ args: Arguments) throws -> CheckSpec {
        guard let value = args["check"] else { throw HostError.invalidArguments("check must be a check") }
        return try decode(value)
    }

    private static func decode(_ value: JSONValue) throws -> CheckSpec {
        do { return try value.decode(CheckSpec.self) } catch { throw HostError.invalidArguments("Not a check: needs at least a kind") }
    }

    private static func summary(_ result: CheckResult) -> JSONValue {
        var item: [String: JSONValue] = ["kind": .string(result.check.kind), "passed": .bool(result.passed)]
        if let message = result.message { item["message"] = .string(message) }
        return .object(item)
    }

    private static func combine(_ check: CheckSpec, _ args: Arguments, _ context: CheckContext, needAll: Bool) async throws -> CheckOutcome {
        var results: [CheckResult] = []
        for sub in try subchecks(args) {
            let result = await context.registry.run(sub, context: context)
            results.append(result)
            // Stop as soon as the answer is known.
            if needAll ? !result.passed : result.passed { break }
        }
        let passed = needAll ? results.allSatisfy(\.passed) : results.contains(where: \.passed)
        return CheckOutcome(passed: passed, observed: .array(results.map(summary)))
    }

    /// Passes only when the inner check ran and failed: an inner error is not a pass.
    private static func negate(_ check: CheckSpec, _ args: Arguments, _ context: CheckContext) async throws -> CheckOutcome {
        let (result, error) = await context.registry.evaluate(try subcheck(args), context: context)
        if let error { throw HostError(error.code, "The check inside not could not run: \(error.message)") }
        return CheckOutcome(passed: !result.passed, observed: summary(result))
    }

    /// `{"actual": {"$step": …}, "expected": …}` or `{"step": "id", "path": "a.b", "expected": …}`.
    private static func equals(_ check: CheckSpec, _ args: Arguments, _ context: CheckContext) async throws -> CheckOutcome {
        guard let expected = args.values["expected"] else { throw HostError.invalidArguments("equals needs expected") }
        let actual: JSONValue
        if let given = args.values["actual"] {
            actual = given
        } else if let step = try args.optionalString("step") {
            guard let output = context.stepOutputs[step] else { throw HostError.invalidArguments("Step \(step) has no output yet") }
            let path = try args.optionalString("path") ?? ""
            guard let found = StepResolver.value(at: path, in: output) else {
                return CheckOutcome(passed: false, observed: .null, message: "Step \(step) has no value at \(path)")
            }
            actual = found
        } else {
            throw HostError.invalidArguments("equals needs actual, or step and path")
        }
        let caseInsensitive = try args.bool("case_insensitive")
        let passed: Bool
        if caseInsensitive, let a = actual.stringValue, let b = expected.stringValue {
            passed = a.compare(b, options: [.caseInsensitive]) == .orderedSame
        } else {
            passed = actual == expected
        }
        return CheckOutcome(passed: passed, observed: actual)
    }
}
