import Foundation
import HostKit

/// One thing the host can do. An MCP tool and a task step are the same operation: the server lists
/// operations as tools, and a task's steps name them in `op`.
public struct OperationSpec: Sendable {
    public enum Group: String, Codable, Sendable {
        /// arc-cua's driver tools, with its exact names, schemas and results.
        case driver
        /// Semantic operations that pick a channel themselves (act on a selector, type into a field).
        case semantic
        case app
        case data
        case scripting
        case system
    }

    public var name: String
    public var title: String
    public var description: String
    /// JSON Schema for the arguments.
    public var inputSchema: JSONValue
    public var opClass: OpClass
    public var group: Group
    public var readOnly: Bool
    public var destructive: Bool
    public var idempotent: Bool
    /// The operation reaches beyond this Mac (opens a URL, sends through an app).
    public var openWorld: Bool
    /// It works through the screen: windows read through accessibility, pixels, or input. While the screen is locked
    /// macOS hides windows and refuses screenshots and input, so it is refused at once then (`screen_locked`).
    public var needsScreen: Bool

    public init(
        name: String, title: String, description: String, inputSchema: JSONValue, opClass: OpClass, group: Group,
        readOnly: Bool = false, destructive: Bool = false, idempotent: Bool = false, openWorld: Bool = false, needsScreen: Bool = false
    ) {
        self.name = name; self.title = title; self.description = description; self.inputSchema = inputSchema
        self.opClass = opClass; self.group = group; self.readOnly = readOnly; self.destructive = destructive
        self.idempotent = idempotent; self.openWorld = openWorld; self.needsScreen = needsScreen
    }
}

/// What an operation returns.
public struct OperationResult: Sendable {
    /// The result as tools return it (`structuredContent`).
    public var structured: JSONValue
    /// PNG images, sent as image content.
    public var images: [Data]
    /// The channel that carried the action, for the action log and channel-mix metrics.
    public var channel: ChannelUse?
    /// done, changed, stale, refused… as arc-cua reports `status`; "done" for reads.
    public var status: String
    /// A short summary for the action log; the structured result is used when nil.
    public var summary: JSONValue?

    public init(_ structured: JSONValue = [:], images: [Data] = [], channel: ChannelUse? = nil, status: String = "done", summary: JSONValue? = nil) {
        self.structured = structured; self.images = images; self.channel = channel; self.status = status; self.summary = summary
    }
}

public typealias OperationHandler = @Sendable (Arguments, OperationContext) async throws -> OperationResult

public struct HostOperation: Sendable {
    public var spec: OperationSpec
    public var handler: OperationHandler

    public init(_ spec: OperationSpec, handler: @escaping OperationHandler) {
        self.spec = spec
        self.handler = handler
    }

    /// Refuses the operation at once when it needs the screen and the screen is locked, rather than letting it time
    /// out against windows macOS hides. Every caller checks before running it: direct tool calls and task steps.
    public func checkScreen(_ screen: ScreenLockSource) throws {
        guard spec.needsScreen, screen.isLocked else { return }
        throw HostError.screenLocked(spec.name)
    }
}

/// Every operation the host offers, in registration order.
public final class OperationRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var operations: [String: HostOperation] = [:]
    private var order: [String] = []

    public init() {}

    public func register(_ operation: HostOperation) {
        lock.withLock {
            if operations[operation.spec.name] == nil { order.append(operation.spec.name) }
            operations[operation.spec.name] = operation
        }
    }

    public func register(_ spec: OperationSpec, handler: @escaping OperationHandler) {
        register(HostOperation(spec, handler: handler))
    }

    public func operation(named name: String) -> HostOperation? { lock.withLock { operations[name] } }

    public var all: [HostOperation] { lock.withLock { order.compactMap { operations[$0] } } }

    public var names: [String] { lock.withLock { order } }
}

/// JSON Schema helpers, so operation schemas read as data.
public enum Schema {
    public static func object(_ properties: [String: JSONValue], required: [String] = [], additional: Bool = false) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "object", "properties": .object(properties)]
        if !required.isEmpty { schema["required"] = .array(required.map(JSONValue.string)) }
        if !additional { schema["additionalProperties"] = false }
        return .object(schema)
    }

    public static func string(_ description: String? = nil, enum values: [String]? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "string"]
        if let description { schema["description"] = .string(description) }
        if let values { schema["enum"] = .array(values.map(JSONValue.string)) }
        return .object(schema)
    }

    public static func integer(_ description: String? = nil, minimum: Int? = nil, maximum: Int? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "integer"]
        if let description { schema["description"] = .string(description) }
        if let minimum { schema["minimum"] = .number(Double(minimum)) }
        if let maximum { schema["maximum"] = .number(Double(maximum)) }
        return .object(schema)
    }

    public static func number(_ description: String? = nil, minimum: Double? = nil, maximum: Double? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "number"]
        if let description { schema["description"] = .string(description) }
        if let minimum { schema["minimum"] = .number(minimum) }
        if let maximum { schema["maximum"] = .number(maximum) }
        return .object(schema)
    }

    public static func boolean(_ description: String? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "boolean"]
        if let description { schema["description"] = .string(description) }
        return .object(schema)
    }

    public static func array(_ items: JSONValue, description: String? = nil, minItems: Int? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "array", "items": items]
        if let description { schema["description"] = .string(description) }
        if let minItems { schema["minItems"] = .number(Double(minItems)) }
        return .object(schema)
    }

    public static func any(_ description: String? = nil) -> JSONValue {
        description.map { ["description": .string($0)] } ?? [:]
    }

    /// An element selector (HostKit `ElementSelector`).
    public static let selector: JSONValue = object([
        "role": string("Accessibility role, with or without the AX prefix: button, text_field, AXCheckBox…"),
        "subrole": string(),
        "name": string("Exact name, case-insensitive"),
        "name_contains": string(),
        "value": string(),
        "value_contains": string(),
        "identifier": string("AXIdentifier or a web element's id"),
        "index": integer("Which match, from 0, when several match", minimum: 0),
        "within": ["type": "object", "description": "Only inside an element matching this selector (a sheet, a row)"],
    ], additional: false)

    /// Where an operation finds its app: a pid, or a name or bundle id.
    public static let appProperties: [String: JSONValue] = [
        "pid": integer("The app's process id"),
        "app": string("The app's name or bundle id, when pid is not given"),
    ]
}
