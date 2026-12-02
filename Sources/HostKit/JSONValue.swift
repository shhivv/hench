import Foundation

/// A JSON value: tool arguments and results, ledger subjects, evidence and trace records.
public enum JSONValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // Whole numbers go out without a fraction, as pids and ids are read back as integers.
            if value.rounded() == value, abs(value) < 9e15 { try container.encode(Int64(value)) }
            else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

public extension JSONValue {
    subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case .array(let array) = self, array.indices.contains(index) { return array[index] }
        return nil
    }

    var isNull: Bool { self == .null }
    var stringValue: String? { if case .string(let value) = self { return value }; return nil }
    var boolValue: Bool? { if case .bool(let value) = self { return value }; return nil }
    var doubleValue: Double? { if case .number(let value) = self { return value }; return nil }
    var arrayValue: [JSONValue]? { if case .array(let value) = self { return value }; return nil }
    var objectValue: [String: JSONValue]? { if case .object(let value) = self { return value }; return nil }

    /// The number as an integer, only when it is whole.
    var intValue: Int? {
        guard case .number(let value) = self, value.rounded() == value, abs(value) < 9e15 else { return nil }
        return Int(value)
    }

    /// From a Foundation JSON object (`JSONSerialization`, property lists, AX attribute dictionaries).
    /// Values JSON cannot hold become their description.
    init(any value: Any?) {
        switch value {
        case nil, is NSNull: self = .null
        case let value as JSONValue: self = value
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { self = .bool(number.boolValue) }
            else { self = .number(number.doubleValue) }
        case let string as String: self = .string(string)
        case let array as [Any]: self = .array(array.map { JSONValue(any: $0) })
        case let object as [String: Any]: self = .object(object.mapValues { JSONValue(any: $0) })
        case let date as Date: self = .string(ISO8601DateFormatter().string(from: date))
        case let url as URL: self = .string(url.absoluteString)
        case let data as Data: self = .string(data.base64EncodedString())
        case let value?: self = .string(String(describing: value))
        }
    }

    /// As a Foundation JSON object, for `JSONSerialization`.
    var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .number(let value): return intValue.map { $0 as Any } ?? value
        case .string(let value): return value
        case .array(let value): return value.map(\.any)
        case .object(let value): return value.mapValues(\.any)
        }
    }

    /// Any `Encodable` value as JSON.
    static func encode<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    /// This JSON as a `Decodable` type.
    func decode<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(self))
    }

    /// Compact JSON text. Keys are sorted, so equal values give equal text (hashing, audit chains).
    func jsonString(pretty: Bool = false) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Parse JSON text.
    static func parse(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }
}

/// Arguments of a tool call or step, with typed accessors that fail as `invalid_arguments`.
public struct Arguments: Sendable {
    public let values: [String: JSONValue]
    public init(_ values: [String: JSONValue]) { self.values = values }
    public init(_ value: JSONValue?) { self.values = value?.objectValue ?? [:] }

    public subscript(key: String) -> JSONValue? { values[key].flatMap { $0.isNull ? nil : $0 } }

    public func string(_ key: String) throws -> String {
        guard let value = self[key]?.stringValue else { throw HostError.invalidArguments("\(key) must be a string") }
        return value
    }
    public func optionalString(_ key: String) throws -> String? {
        guard let value = self[key] else { return nil }
        guard let string = value.stringValue else { throw HostError.invalidArguments("\(key) must be a string") }
        return string
    }
    public func int(_ key: String) throws -> Int {
        guard let value = self[key]?.intValue else { throw HostError.invalidArguments("\(key) must be an integer") }
        return value
    }
    public func optionalInt(_ key: String) throws -> Int? {
        guard let value = self[key] else { return nil }
        guard let int = value.intValue else { throw HostError.invalidArguments("\(key) must be an integer") }
        return int
    }
    public func double(_ key: String) throws -> Double {
        guard let value = self[key]?.doubleValue else { throw HostError.invalidArguments("\(key) must be a number") }
        return value
    }
    public func optionalDouble(_ key: String) throws -> Double? {
        guard let value = self[key] else { return nil }
        guard let number = value.doubleValue else { throw HostError.invalidArguments("\(key) must be a number") }
        return number
    }
    public func bool(_ key: String, default fallback: Bool = false) throws -> Bool {
        guard let value = self[key] else { return fallback }
        guard let bool = value.boolValue else { throw HostError.invalidArguments("\(key) must be true or false") }
        return bool
    }
    public func strings(_ key: String) throws -> [String] {
        guard let value = self[key] else { return [] }
        if let single = value.stringValue { return [single] }
        guard let array = value.arrayValue, array.allSatisfy({ $0.stringValue != nil }) else {
            throw HostError.invalidArguments("\(key) must be a string or an array of strings")
        }
        return array.compactMap(\.stringValue)
    }
}
