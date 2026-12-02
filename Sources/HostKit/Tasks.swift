import Foundation

/// A bounded task a planner hands the host. The host runs its steps through the channel ladder,
/// checks the end state itself, and records what it changed so it can clean up.
///
/// Steps name host operations (the same names as the MCP tools). Arguments may refer to inputs as
/// `{"$input": "name"}` and to an earlier step's result as `{"$step": "id", "path": "a.b.0"}`, so a
/// secret is entered without the planner or the logs ever holding it.
public struct TaskSpec: Codable, Sendable {
    public var goal: String
    /// The app the task is about: a name or bundle id. Policy checks it.
    public var app: String?
    public var inputs: [String: JSONValue]
    /// Inputs whose values are never logged, returned or shown; values may be `keychain:service/account`.
    public var secretInputs: [String]
    public var steps: [StepSpec]
    /// Checks the host runs at the end. A task completes only when all pass.
    public var verification: [CheckSpec]
    /// Free-text limits for whoever plans steps; the host enforces policy, risks and max_actions itself.
    public var constraints: [String]
    public var allowedRisks: [RiskCategory]
    public var maxActions: Int
    public var timeoutS: Double
    public var cleanup: CleanupMode
    /// Validate and plan, act on nothing.
    public var dryRun: Bool

    public init(
        goal: String, app: String? = nil, inputs: [String: JSONValue] = [:], secretInputs: [String] = [],
        steps: [StepSpec] = [], verification: [CheckSpec] = [], constraints: [String] = [],
        allowedRisks: [RiskCategory] = [], maxActions: Int = 50, timeoutS: Double = 300, cleanup: CleanupMode = .restore,
        dryRun: Bool = false
    ) {
        self.goal = goal; self.app = app; self.inputs = inputs; self.secretInputs = secretInputs; self.steps = steps
        self.verification = verification; self.constraints = constraints; self.allowedRisks = allowedRisks
        self.maxActions = maxActions; self.timeoutS = timeoutS; self.cleanup = cleanup; self.dryRun = dryRun
    }

    enum CodingKeys: String, CodingKey {
        case goal, app, inputs, steps, verification, constraints, cleanup
        case secretInputs = "secret_inputs", allowedRisks = "allowed_risks", maxActions = "max_actions"
        case timeoutS = "timeout_s", dryRun = "dry_run"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        goal = try c.decode(String.self, forKey: .goal)
        app = try c.decodeIfPresent(String.self, forKey: .app)
        inputs = try c.decodeIfPresent([String: JSONValue].self, forKey: .inputs) ?? [:]
        secretInputs = try c.decodeIfPresent([String].self, forKey: .secretInputs) ?? []
        steps = try c.decodeIfPresent([StepSpec].self, forKey: .steps) ?? []
        verification = try c.decodeIfPresent([CheckSpec].self, forKey: .verification) ?? []
        constraints = try c.decodeIfPresent([String].self, forKey: .constraints) ?? []
        allowedRisks = try c.decodeIfPresent([RiskCategory].self, forKey: .allowedRisks) ?? []
        maxActions = try c.decodeIfPresent(Int.self, forKey: .maxActions) ?? 50
        timeoutS = try c.decodeIfPresent(Double.self, forKey: .timeoutS) ?? 300
        cleanup = try c.decodeIfPresent(CleanupMode.self, forKey: .cleanup) ?? .restore
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
    }

    /// Problems that make the task unrunnable, empty when it is valid.
    public func problems() -> [String] {
        var problems: [String] = []
        if goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { problems.append("goal must not be empty") }
        if maxActions < 1 { problems.append("max_actions must be at least 1") }
        if timeoutS <= 0 { problems.append("timeout_s must be positive") }
        for name in secretInputs where inputs[name] == nil { problems.append("secret_inputs names \(name), which is not an input") }
        var seen = Set<String>()
        for (index, step) in steps.enumerated() {
            if step.op.isEmpty { problems.append("steps[\(index)].op must not be empty") }
            if let id = step.id, !seen.insert(id).inserted { problems.append("steps[\(index)].id \(id) is used twice") }
        }
        return problems
    }
}

public enum CleanupMode: String, Codable, Sendable {
    /// Close what the run opened, unpark windows, restore the clipboard and the user's focus (default).
    case restore
    /// Leave apps and windows open (the user will look at the result); still restore focus and clipboard.
    case keep
    /// Undo everything reversible, including files the run wrote.
    case undoAll = "undo_all"
}

/// One host operation in a task.
public struct StepSpec: Codable, Sendable {
    public var id: String?
    /// An operation name: an MCP tool name such as `app_open`, `observe`, `act_on`, `script_run`, `file_write`.
    public var op: String
    public var args: [String: JSONValue]
    /// Checks right after this step; a failure stops the task unless `on_failure` says otherwise.
    public var expect: [CheckSpec]
    public var onFailure: FailurePolicy

    public enum FailurePolicy: String, Codable, Sendable { case stop, `continue`, ask }

    public init(id: String? = nil, op: String, args: [String: JSONValue] = [:], expect: [CheckSpec] = [], onFailure: FailurePolicy = .stop) {
        self.id = id; self.op = op; self.args = args; self.expect = expect; self.onFailure = onFailure
    }

    enum CodingKeys: String, CodingKey { case id, op, args, expect, onFailure = "on_failure" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        op = try c.decode(String.self, forKey: .op)
        args = try c.decodeIfPresent([String: JSONValue].self, forKey: .args) ?? [:]
        expect = try c.decodeIfPresent([CheckSpec].self, forKey: .expect) ?? []
        onFailure = try c.decodeIfPresent(FailurePolicy.self, forKey: .onFailure) ?? .stop
    }
}

/// A check the host runs itself, through the same tier as the action or a more semantic one,
/// never by trusting that an action ran. Kinds: `file_exists`, `file_contains`, `app_running`,
/// `window_exists`, `element_exists`, `element_value`, `script_equals`, `shell_succeeds`,
/// `clipboard_equals`, `defaults_equals`, `url_matches`, `menu_checked`…
public struct CheckSpec: Codable, Hashable, Sendable {
    public var kind: String
    public var args: [String: JSONValue]
    public var description: String?

    public init(kind: String, args: [String: JSONValue] = [:], description: String? = nil) {
        self.kind = kind; self.args = args; self.description = description
    }

    enum CodingKeys: String, CodingKey { case kind, args, description }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        args = try c.decodeIfPresent([String: JSONValue].self, forKey: .args) ?? [:]
        description = try c.decodeIfPresent(String.self, forKey: .description)
    }
}

public struct CheckResult: Codable, Hashable, Sendable {
    public var check: CheckSpec
    public var passed: Bool
    /// What the host actually saw (the file's text, the element's value…), redacted.
    public var observed: JSONValue?
    public var message: String?
    public var channel: ChannelUse?
    public var elapsedMs: Double

    public init(check: CheckSpec, passed: Bool, observed: JSONValue? = nil, message: String? = nil, channel: ChannelUse? = nil, elapsedMs: Double = 0) {
        self.check = check; self.passed = passed; self.observed = observed; self.message = message
        self.channel = channel; self.elapsedMs = elapsedMs
    }
}

/// Selects an element without knowing its id, for planned steps and checks. All given fields must match.
public struct ElementSelector: Codable, Hashable, Sendable {
    public var role: String?
    public var subrole: String?
    /// Exact name, case-insensitive.
    public var name: String?
    /// Substring of the name, case-insensitive.
    public var nameContains: String?
    public var value: String?
    public var valueContains: String?
    /// The AXIdentifier, or a web element's id.
    public var identifier: String?
    /// Which match, counting from 0 in reading order, when several match.
    public var index: Int?
    /// Only within an element matching this selector (a sheet, a group, a row).
    public var within: Box?

    public final class Box: Codable, Hashable, @unchecked Sendable {
        public let selector: ElementSelector
        public init(_ selector: ElementSelector) { self.selector = selector }
        public static func == (lhs: Box, rhs: Box) -> Bool { lhs.selector == rhs.selector }
        public func hash(into hasher: inout Hasher) { hasher.combine(selector) }
        public init(from decoder: Decoder) throws { selector = try ElementSelector(from: decoder) }
        public func encode(to encoder: Encoder) throws { try selector.encode(to: encoder) }
    }

    public init(role: String? = nil, subrole: String? = nil, name: String? = nil, nameContains: String? = nil, value: String? = nil,
                valueContains: String? = nil, identifier: String? = nil, index: Int? = nil, within: ElementSelector? = nil) {
        self.role = role; self.subrole = subrole; self.name = name; self.nameContains = nameContains; self.value = value
        self.valueContains = valueContains; self.identifier = identifier; self.index = index; self.within = within.map(Box.init)
    }

    enum CodingKeys: String, CodingKey {
        case role, subrole, name, value, identifier, index, within
        case nameContains = "name_contains", valueContains = "value_contains"
    }

    /// Whether one element matches, ignoring `index` and `within`.
    public func matches(_ element: Element) -> Bool {
        func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        func has(_ a: String, _ b: String) -> Bool { a.range(of: b, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        let valueText = element.value.map { $0.stringValue ?? $0.jsonString() } ?? ""
        // Roles match with or without the accessibility prefix on either side: "AXButton" and "Button" are one role.
        func bare(_ role: String) -> String { role.lowercased().hasPrefix("ax") && role.count > 2 ? String(role.dropFirst(2)) : role }
        if let role, !same(bare(element.role), bare(role)) { return false }
        if let subrole, !(element.subrole.map { same(bare($0), bare(subrole)) } ?? false) { return false }
        if let name, !same(element.name, name) { return false }
        if let nameContains, !has(element.name, nameContains) { return false }
        if let value, !same(valueText, value) { return false }
        if let valueContains, !has(valueText, valueContains) { return false }
        if let identifier, element.metadata["identifier"]?.stringValue != identifier { return false }
        return true
    }

    /// The matching elements of a snapshot, in order, honouring `within` and `index`.
    public func select(in elements: [Element]) -> [Element] {
        var pool = elements
        if let within = within?.selector {
            let containers = Set(within.select(in: elements).map(\.id))
            let parents = Dictionary(elements.map { ($0.id, $0.parentID) }, uniquingKeysWith: { a, _ in a })
            pool = elements.filter { element in
                var current = element.parentID
                var hops = 0
                while let id = current, hops < 64 {
                    if containers.contains(id) { return true }
                    current = parents[id] ?? nil
                    hops += 1
                }
                return false
            }
        }
        let matches = pool.filter(matches)
        if let index { return matches.indices.contains(index) ? [matches[index]] : [] }
        return matches
    }
}

public enum TaskStatus: String, Codable, Sendable {
    case queued = "QUEUED"
    case running = "RUNNING"
    case needsInput = "NEEDS_INPUT"
    case needsApproval = "NEEDS_APPROVAL"
    case complete = "SUBTASK_COMPLETE"
    case blocked = "BLOCKED"
    case failed = "FAILED"
    case cancelled = "CANCELLED"

    public var isTerminal: Bool { [.complete, .blocked, .failed, .cancelled].contains(self) }
}

/// One action the host took, for the task's evidence and the audit log. Arguments are redacted.
public struct ActionLogEntry: Codable, Hashable, Sendable {
    public var index: Int
    public var stepID: String?
    public var op: String
    public var args: JSONValue
    public var channel: ChannelUse?
    /// done, changed, stale, refused, failed, skipped.
    public var status: String
    public var error: HostError?
    public var startedAtMs: Int64
    public var elapsedMs: Double
    /// A short summary of the result (element ids, paths, exit status), redacted.
    public var summary: JSONValue?

    public init(index: Int, stepID: String?, op: String, args: JSONValue, channel: ChannelUse?, status: String, error: HostError? = nil,
                startedAtMs: Int64, elapsedMs: Double, summary: JSONValue? = nil) {
        self.index = index; self.stepID = stepID; self.op = op; self.args = args; self.channel = channel; self.status = status
        self.error = error; self.startedAtMs = startedAtMs; self.elapsedMs = elapsedMs; self.summary = summary
    }
}
