import Foundation
import HostKit

/// `tools/call` results in arc-cua's shape, so its benchmark harness reads ours unchanged.
enum ToolResult {
    /// Text content first (compact JSON of the structured result), then any images.
    static func success(_ output: ToolOutput) -> JSONValue {
        var content: [JSONValue] = [["type": "text", "text": .string(output.text ?? Wire.text(output.structured))]]
        for image in output.images {
            content.append(["type": "image", "data": .string(image.data.base64EncodedString()), "mimeType": .string(image.mimeType)])
        }
        return ["content": .array(content), "structuredContent": output.structured]
    }

    /// A tool error: the message as text, `{code, message}` as structured content, `isError` true.
    static func failure(_ error: HostError) -> JSONValue {
        let message = error.message.isEmpty ? error.code.rawValue : error.message
        var structured: [String: JSONValue] = ["code": .string(error.code.rawValue), "message": .string(message)]
        // arc-cua never sends details; ours appear only when a tool supplies them.
        if let details = error.details { structured["details"] = .object(details) }
        return [
            "content": [["type": "text", "text": .string(message)]],
            "structuredContent": .object(structured),
            "isError": true,
        ]
    }

    /// Whether a rendered result is a tool error.
    static func isError(_ result: JSONValue) -> Bool { result["isError"]?.boolValue == true }
}

/// The part of JSON Schema that arc-cua enforced through Python's call signatures: required and unexpected
/// arguments, and the top-level types. Anything finer is the tool's job.
enum ArgumentCheck {
    static func validate(_ arguments: [String: JSONValue], against schema: JSONValue, tool: String) throws {
        let properties = schema["properties"]?.objectValue ?? [:]
        for case .string(let name) in schema["required"]?.arrayValue ?? [] where arguments[name] == nil {
            throw HostError.invalidArguments("\(tool) is missing the required argument \(name)")
        }
        if schema["additionalProperties"] == .bool(false) {
            for name in arguments.keys.sorted() where properties[name] == nil {
                throw HostError.invalidArguments("\(tool) got an unexpected argument \(name)")
            }
        }
        for (name, value) in arguments {
            guard let types = allowedTypes(properties[name]?["type"]), !types.contains(where: { matches(value, $0) }) else { continue }
            throw HostError.invalidArguments("\(name) must be \(types.joined(separator: " or "))")
        }
    }

    private static func allowedTypes(_ type: JSONValue?) -> [String]? {
        switch type {
        case .string(let single)?: return [single]
        case .array(let many)?: return many.compactMap(\.stringValue)
        default: return nil
        }
    }

    private static func matches(_ value: JSONValue, _ type: String) -> Bool {
        switch (type, value) {
        case ("null", .null), ("boolean", .bool), ("number", .number), ("string", .string), ("array", .array), ("object", .object):
            return true
        case ("integer", .number): return value.intValue != nil
        default: return false
        }
    }
}
