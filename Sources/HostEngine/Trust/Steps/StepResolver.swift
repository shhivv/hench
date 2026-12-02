import Foundation
import HostKit

/// A task's inputs with Keychain references read, and every secret value, for redaction.
public struct ResolvedInputs: Sendable {
    public var values: [String: JSONValue]
    /// Names of the inputs that are secret.
    public var secretNames: Set<String>
    /// Every secret string, to redact from logs, traces and results.
    public var secrets: [String]

    public init(values: [String: JSONValue], secretNames: Set<String> = [], secrets: [String] = []) {
        self.values = values; self.secretNames = secretNames; self.secrets = secrets
    }
}

/// A step's arguments with every reference replaced.
public struct ResolvedArgs: Sendable {
    public var args: [String: JSONValue]
    /// The secret values these arguments now contain.
    public var secrets: [String]
}

/// Replaces `{"$input": "name"}` and `{"$step": "id", "path": "a.b.0"}` anywhere in step arguments, so a
/// secret reaches the step without the planner or the logs ever holding it. Errors name inputs, steps and
/// paths, never values.
public struct StepResolver: Sendable {
    public let secretStore: SecretStore

    /// Resolves `keychain:` references through `secretStore`.
    public init(secretStore: SecretStore = KeychainSecrets()) {
        self.secretStore = secretStore
    }

    /// Read Keychain references in secret inputs and collect every secret string. Only secret inputs may name
    /// the Keychain; anywhere else `keychain:` is ordinary text.
    public func resolveInputs(_ inputs: [String: JSONValue], secretInputs: [String]) throws -> ResolvedInputs {
        var resolved = ResolvedInputs(values: inputs, secretNames: Set(secretInputs))
        for name in secretInputs.sorted() {
            guard let value = inputs[name] else { throw HostError.invalidArguments("Secret input \(name) has no value") }
            if let text = value.stringValue, text.hasPrefix(KeychainReference.prefix) {
                guard let reference = KeychainReference(text) else {
                    throw HostError.invalidArguments("Secret input \(name) must look like keychain:service/account")
                }
                do {
                    let secret = try secretStore.password(service: reference.service, account: reference.account)
                    resolved.values[name] = .string(secret)
                } catch {
                    let failure = HostError.from(error)
                    throw HostError(failure.code, "Secret input \(name): \(failure.message)")
                }
            }
            resolved.secrets.append(contentsOf: Self.strings(in: resolved.values[name] ?? .null))
        }
        resolved.secrets = Array(Set(resolved.secrets.filter { !$0.isEmpty }))
        return resolved
    }

    /// Replace every reference in `args`.
    public func resolve(_ args: [String: JSONValue], inputs: ResolvedInputs, stepOutputs: [String: JSONValue]) throws -> ResolvedArgs {
        var used: [String] = []
        let resolved = try args.mapValues { try resolveValue($0, inputs, stepOutputs, &used) }
        return ResolvedArgs(args: resolved, secrets: Array(Set(used)))
    }

    private func resolveValue(_ value: JSONValue, _ inputs: ResolvedInputs, _ outputs: [String: JSONValue], _ used: inout [String]) throws -> JSONValue {
        switch value {
        case .array(let items):
            return .array(try items.map { try resolveValue($0, inputs, outputs, &used) })
        case .object(let object):
            switch try Reference(object) {
            case .input(let name):
                guard let found = inputs.values[name] else { throw HostError.invalidArguments("Unknown input \(name)") }
                if inputs.secretNames.contains(name) { used.append(contentsOf: Self.strings(in: found)) }
                return found
            case .step(let id, let path):
                guard let output = outputs[id] else { throw HostError.invalidArguments("Step \(id) has no output yet") }
                guard let found = Self.value(at: path, in: output) else {
                    throw HostError.invalidArguments("Step \(id) has no value at \(path.isEmpty ? "its root" : path)")
                }
                return found
            case nil:
                return .object(try object.mapValues { try resolveValue($0, inputs, outputs, &used) })
            }
        default:
            return value
        }
    }

    /// The value at a dotted path: object keys and array indexes, such as `rows.0.title`. Empty means the whole value.
    public static func value(at path: String, in value: JSONValue) -> JSONValue? {
        guard !path.isEmpty else { return value }
        var current = value
        for part in path.split(separator: ".", omittingEmptySubsequences: false).map(String.init) {
            if let object = current.objectValue, let next = object[part] { current = next }
            else if let array = current.arrayValue, let index = Int(part), array.indices.contains(index) { current = array[index] }
            else { return nil }
        }
        return current
    }

    /// References a task's steps make that cannot work: unknown inputs, steps that are not earlier, malformed objects.
    public static func problems(in spec: TaskSpec) -> [String] {
        var problems: [String] = []
        var earlier = Set<String>()
        func walk(_ value: JSONValue, _ where_: String) {
            switch value {
            case .array(let items): items.forEach { walk($0, where_) }
            case .object(let object):
                do {
                    switch try Reference(object) {
                    case .input(let name) where spec.inputs[name] == nil: problems.append("\(where_) uses unknown input \(name)")
                    case .step(let id, _) where !earlier.contains(id): problems.append("\(where_) uses step \(id), which does not run before it")
                    case .input, .step: break
                    case nil: object.values.forEach { walk($0, where_) }
                    }
                } catch { problems.append("\(where_): \(HostError.from(error).message)") }
            default: break
            }
        }
        for (index, step) in spec.steps.enumerated() {
            walk(.object(step.args), "steps[\(index)]")
            // A step's expectations run after it, so they may check its own result.
            if let id = step.id { earlier.insert(id) }
            for check in step.expect { walk(.object(check.args), "steps[\(index)].expect") }
        }
        for check in spec.verification { walk(.object(check.args), "verification") }
        return problems
    }

    /// Every string nested in a value.
    static func strings(in value: JSONValue) -> [String] {
        switch value {
        case .string(let text): return [text]
        case .array(let items): return items.flatMap(strings)
        case .object(let object): return object.values.flatMap(strings)
        default: return []
        }
    }
}

/// A reference object, or nil for an ordinary object.
private enum Reference {
    case input(String)
    case step(String, path: String)

    init?(_ object: [String: JSONValue]) throws {
        if let name = object["$input"] {
            guard object.count == 1, let name = name.stringValue else {
                throw HostError.invalidArguments(#"An input reference is {"$input": "name"}"#)
            }
            self = .input(name)
        } else if let id = object["$step"] {
            let path = object["path"]
            guard Set(object.keys).isSubset(of: ["$step", "path"]), let id = id.stringValue, path == nil || path?.stringValue != nil else {
                throw HostError.invalidArguments(#"A step reference is {"$step": "id", "path": "a.b.0"}"#)
            }
            self = .step(id, path: path?.stringValue ?? "")
        } else {
            return nil
        }
    }
}
