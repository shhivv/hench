import Foundation
import HostKit

/// A JSON-RPC request id: a string or a number. 1 and "1" are different ids.
public struct RequestID: Hashable, Sendable, CustomStringConvertible, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral {
    public let value: JSONValue

    public init(_ value: Int) { self.value = .number(Double(value)) }
    public init(_ value: String) { self.value = .string(value) }
    public init(integerLiteral value: Int) { self.init(value) }
    public init(stringLiteral value: String) { self.init(value) }

    /// Nil for null, absent or structured JSON, which cannot be an id.
    public init?(json: JSONValue?) {
        switch json {
        case .string(let text)?: self.value = .string(text)
        case .number(let number)?: self.value = .number(number)
        default: return nil
        }
    }

    public var description: String { Wire.text(value) }
}

/// A JSON-RPC error object.
public struct JSONRPCError: Error, Hashable, Sendable, CustomStringConvertible {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public var description: String { "\(code): \(message)" }

    /// Text that is not JSON; arc-cua's reply, word for word.
    public static let parseError = JSONRPCError(code: -32700, message: "Parse error")
    /// JSON that is not a JSON-RPC message.
    public static func invalidRequest(_ message: String = "Invalid Request") -> JSONRPCError { .init(code: -32600, message: message) }
    /// A method this server does not implement; arc-cua's wording.
    public static func methodNotFound(_ method: String) -> JSONRPCError { .init(code: -32601, message: "Unknown method \(method)") }
    /// Parameters that do not fit the method.
    public static func invalidParams(_ message: String) -> JSONRPCError { .init(code: -32602, message: message) }
    /// A failure inside the server.
    public static func internalError(_ message: String, data: JSONValue? = nil) -> JSONRPCError {
        .init(code: -32603, message: message, data: data)
    }
    /// The request needs a client capability it did not declare (2026-07-28).
    public static func missingClientCapability(_ required: JSONValue) -> JSONRPCError {
        .init(code: -32021, message: "Missing required client capability", data: ["requiredCapabilities": required])
    }
    /// The request's protocol version is not one this server speaks (2026-07-28).
    public static func unsupportedProtocolVersion(requested: String, supported: [String]) -> JSONRPCError {
        .init(code: -32022, message: "Unsupported protocol version",
              data: ["supported": .array(supported.map(JSONValue.string)), "requested": .string(requested)])
    }

    /// The error object as JSON.
    public var json: JSONValue {
        var object: [String: JSONValue] = ["code": .number(Double(code)), "message": .string(message)]
        if let data { object["data"] = data }
        return .object(object)
    }

    /// Reads an error object; nil when it has no integer code.
    public init?(json: JSONValue?) {
        guard let code = json?["code"]?.intValue else { return nil }
        self.init(code: code, message: json?["message"]?.stringValue ?? "", data: json?["data"])
    }
}

/// One JSON-RPC 2.0 message, as one line on the wire.
public enum JSONRPCMessage: Hashable, Sendable {
    case request(RequestID, method: String, params: JSONValue?)
    case notification(method: String, params: JSONValue?)
    case result(RequestID, JSONValue)
    case error(RequestID?, JSONRPCError)

    /// Parses one line. Throws `parseError` for text that is not JSON and `invalidRequest` for JSON that is no message.
    public init(parsing data: Data) throws {
        guard let value = try? Wire.decode(data) else { throw JSONRPCError.parseError }
        try self.init(json: value)
    }

    /// Reads a message from parsed JSON.
    public init(json value: JSONValue) throws {
        guard let object = value.objectValue else { throw JSONRPCError.invalidRequest() }
        if let method = object["method"]?.stringValue {
            // arc-cua treats a null id as a notification, and so do we.
            if let id = RequestID(json: object["id"]) { self = .request(id, method: method, params: object["params"]) }
            else { self = .notification(method: method, params: object["params"]) }
        } else if let result = object["result"], let id = RequestID(json: object["id"]) {
            self = .result(id, result)
        } else if let error = JSONRPCError(json: object["error"]) {
            self = .error(RequestID(json: object["id"]), error)
        } else {
            throw JSONRPCError.invalidRequest()
        }
    }

    /// The message as JSON, with `"jsonrpc": "2.0"`.
    public var json: JSONValue {
        var object: [String: JSONValue] = ["jsonrpc": "2.0"]
        switch self {
        case .request(let id, let method, let params):
            object["id"] = id.value
            object["method"] = .string(method)
            if let params { object["params"] = params }
        case .notification(let method, let params):
            object["method"] = .string(method)
            if let params { object["params"] = params }
        case .result(let id, let result):
            object["id"] = id.value
            object["result"] = result
        case .error(let id, let error):
            object["id"] = id?.value ?? .null
            object["error"] = error.json
        }
        return .object(object)
    }

    /// The message as one line of JSON, without the newline.
    public func encoded() -> Data { Wire.encode(json) }
}
