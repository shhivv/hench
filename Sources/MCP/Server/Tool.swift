import Foundation
import HostKit

/// A tool a planner can call: its definition as `tools/list` shows it, and how the server runs it.
public struct MCPTool: Sendable {
    /// Whether a call may run as a task (2025-11-25's `execution.taskSupport`).
    public enum TaskSupport: String, Sendable {
        /// Always answered inline (the default).
        case forbidden
        /// Inline, or as a task when the client can take one.
        case optional
        /// Only as a task.
        case required
    }

    /// Hints about the tool's behaviour. Clients treat them as untrusted.
    public struct Annotations: Hashable, Sendable {
        public var title: String?
        public var readOnlyHint: Bool?
        public var destructiveHint: Bool?
        public var idempotentHint: Bool?
        public var openWorldHint: Bool?

        public init(title: String? = nil, readOnlyHint: Bool? = nil, destructiveHint: Bool? = nil,
                    idempotentHint: Bool? = nil, openWorldHint: Bool? = nil) {
            self.title = title
            self.readOnlyHint = readOnlyHint
            self.destructiveHint = destructiveHint
            self.idempotentHint = idempotentHint
            self.openWorldHint = openWorldHint
        }

        /// The annotations as JSON, unset hints left out.
        public var json: JSONValue {
            var object: [String: JSONValue] = [:]
            if let title { object["title"] = .string(title) }
            if let readOnlyHint { object["readOnlyHint"] = .bool(readOnlyHint) }
            if let destructiveHint { object["destructiveHint"] = .bool(destructiveHint) }
            if let idempotentHint { object["idempotentHint"] = .bool(idempotentHint) }
            if let openWorldHint { object["openWorldHint"] = .bool(openWorldHint) }
            return .object(object)
        }
    }

    /// A schema that accepts only an empty object, for tools without parameters.
    public static let noArguments: JSONValue = ["type": "object", "additionalProperties": false]

    public var name: String
    public var title: String?
    public var description: String?
    public var inputSchema: JSONValue
    public var outputSchema: JSONValue?
    public var annotations: Annotations?
    public var taskSupport: TaskSupport
    /// Run alongside other requests rather than in turn. Honoured only when `annotations.readOnlyHint` is true.
    public var concurrent: Bool

    public init(name: String, title: String? = nil, description: String? = nil, inputSchema: JSONValue = MCPTool.noArguments,
                outputSchema: JSONValue? = nil, annotations: Annotations? = nil, taskSupport: TaskSupport = .forbidden,
                concurrent: Bool = false) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.outputSchema = outputSchema
        self.annotations = annotations
        self.taskSupport = taskSupport
        self.concurrent = concurrent
    }

    /// Whether calls skip the serial queue. Only read-only tools may, so concurrent calls cannot fight over the Mac.
    public var runsConcurrently: Bool { concurrent && annotations?.readOnlyHint == true }

    /// The definition as `tools/list` returns it for a protocol revision.
    func json(for era: ProtocolEra) -> JSONValue {
        var object: [String: JSONValue] = ["name": .string(name), "inputSchema": inputSchema]
        if let title { object["title"] = .string(title) }
        if let description { object["description"] = .string(description) }
        if let outputSchema { object["outputSchema"] = outputSchema }
        if let annotations { object["annotations"] = annotations.json }
        // Only 2025-11-25 declares task support per tool; under the 2026-07-28 extension the server decides.
        if case .legacy(let version) = era, MCPProtocol.legacyHasTasks(version), taskSupport != .forbidden {
            object["execution"] = ["taskSupport": .string(taskSupport.rawValue)]
        }
        return .object(object)
    }
}

/// An image a tool returns, sent as image content rather than inside the JSON.
public struct ToolImage: Hashable, Sendable {
    public var data: Data
    public var mimeType: String

    public init(_ data: Data, mimeType: String = "image/png") {
        self.data = data
        self.mimeType = mimeType
    }
}

/// What a tool handler returns. The text content is the compact JSON of `structured` unless `text` replaces it.
public struct ToolOutput: Sendable {
    public var structured: JSONValue
    public var images: [ToolImage]
    public var text: String?

    public init(structured: JSONValue = [:], images: [ToolImage] = [], text: String? = nil) {
        self.structured = structured
        self.images = images
        self.text = text
    }
}

/// Runs one tool call. Throw `HostError` for a tool error with a stable code.
public typealias ToolHandler = @Sendable (Arguments, RequestContext) async throws -> ToolOutput
