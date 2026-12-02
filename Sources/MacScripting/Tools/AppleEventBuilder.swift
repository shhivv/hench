import Foundation
import HostKit

/// Turns a generated tool's arguments into an Apple Event, typing each value by the command's sdef.
/// Values become descriptors, never script text, so no argument can change what the event does.
public struct AppleEventBuilder: Sendable {
    public let dictionary: ScriptingDictionary
    let parser: SpecifierParser

    /// Builds events for the commands of `dictionary`.
    public init(dictionary: ScriptingDictionary) {
        self.dictionary = dictionary
        self.parser = SpecifierParser(naming: dictionary)
    }

    /// The event for a generated tool's call.
    public func request(tool: ScriptingTool, arguments: [String: JSONValue]) throws -> AppleEventRequest {
        try request(command: tool.command, arguments: arguments)
    }

    /// The event for one command. Unknown or missing arguments fail as `invalid_arguments`.
    public func request(command name: String, arguments: [String: JSONValue]) throws -> AppleEventRequest {
        guard let command = dictionary.command(named: name) else { throw HostError.invalidArguments("The dictionary has no command \"\(name)\"") }
        guard let codes = FourCC.eventCode(command.code) else { throw HostError.internalError("Command \(name) has a malformed code") }
        let keys = ScriptingTools.parameterKeys(command)
        let known = Set(keys.map(\.key))
        let unknown = arguments.keys.filter { !known.contains($0) && arguments[$0] != .null }
        guard unknown.isEmpty else {
            throw HostError.invalidArguments("\(name) has no argument \(unknown.sorted().joined(separator: ", ")); it takes \(keys.map(\.key).joined(separator: ", "))")
        }
        // `make new document with properties {...}`: the new object's class names the record's keys.
        let newClass = keys.first { $0.parameter.code == "kocl" }.flatMap { arguments[$0.key]?.stringValue }.flatMap(dictionary.resolveClass)

        var parameters: [AEField] = []
        for (key, parameter) in keys {
            guard let json = arguments[key], json != .null else {
                if !parameter.optional { throw HostError.invalidArguments("\(name) needs \(key)") }
                continue
            }
            guard let code = parameter.code else { throw HostError.internalError("Parameter \(key) of \(name) has no code") }
            let recordClass = code == "prdt" ? newClass : nil
            do {
                parameters.append(AEField(code, try value(json, types: parameter.types, recordClass: recordClass)))
            } catch let error as HostError {
                throw HostError(error.code, "\(key): \(error.message)", details: error.details)
            }
        }
        return AppleEventRequest(eventClass: codes.eventClass, eventID: codes.eventID, parameters: parameters, name: command.name,
                                 readOnly: ScriptingTools.readOnlyCodes.contains(command.code))
    }

    /// A JSON value typed by the first of `types` it fits.
    public func value(_ json: JSONValue, types: [ScriptingDictionary.TypeReference], recordClass: FourCC? = nil) throws -> AEValue {
        guard !types.isEmpty else { return try parser.value(json) }
        var firstError: Error?
        for type in types {
            do { return try value(json, type: type, recordClass: recordClass) } catch { firstError = firstError ?? error }
        }
        if types.count == 1, let firstError { throw firstError }
        throw HostError.invalidArguments("expected \(types.map { ($0.isList ? "list of " : "") + $0.name }.joined(separator: " or ")): \(HostError.from(firstError ?? HostError.invalidArguments("no match")).message)")
    }

    func value(_ json: JSONValue, type: ScriptingDictionary.TypeReference, recordClass: FourCC?) throws -> AEValue {
        guard type.isList else { return try single(json, type.name, recordClass: recordClass) }
        let items = json.arrayValue ?? [json]
        return .list(try items.map { try single($0, type.name, recordClass: recordClass) })
    }

    func single(_ json: JSONValue, _ name: String, recordClass: FourCC?) throws -> AEValue {
        switch TypeCategory(name) {
        case .text:
            guard let text = json.stringValue else { throw mismatch("text", json) }
            return .text(text)
        case .integer:
            guard let int = json.intValue else { throw mismatch("an integer", json) }
            return .integer(int)
        case .real:
            guard let number = json.doubleValue else { throw mismatch("a number", json) }
            return .real(number)
        case .number:
            guard let number = json.doubleValue else { throw mismatch("a number", json) }
            return json.intValue.map(AEValue.integer) ?? .real(number)
        case .boolean:
            guard let bool = json.boolValue else { throw mismatch("true or false", json) }
            return .bool(bool)
        case .date:
            if let text = json.stringValue { return .date(try SpecifierParser.date(text)) }
            return try typedOnly(json, "$date")
        case .file:
            if let text = json.stringValue { return .file(try SpecifierParser.fileURL(text)) }
            return try typedOnly(json, "$file")
        case .record:
            guard let object = json.objectValue, object["path"] == nil else { throw mismatch("a record (object)", json) }
            return .record(try parser.record(object, recordClass: recordClass))
        case .typeName:
            guard let text = json.stringValue ?? json["$class"]?.stringValue else { throw mismatch("a class name", json) }
            guard let code = dictionary.resolveClass(text) else { throw HostError.invalidArguments("no class \"\(text)\"") }
            return .type(code)
        case .specifier:
            if json["insert"] != nil { return try parser.insertion(json) }
            return .specifier(try parser.specifier(json))
        case .location:
            if json["insert"] != nil { return try parser.insertion(json) }
            return .specifier(try parser.specifier(json))
        case .any:
            return try parser.value(json)
        case .list:
            guard json.arrayValue != nil else { throw mismatch("a list", json) }
            return try parser.value(json)
        case .numbers(let count):
            guard let items = json.arrayValue, items.count == count, items.allSatisfy({ $0.doubleValue != nil }) else {
                throw mismatch("a list of \(count) numbers", json)
            }
            return .list(items.map { $0.intValue.map(AEValue.integer) ?? .real($0.doubleValue ?? 0) })
        case .unsupported:
            throw HostError.unsupported("\(name) values cannot be passed as JSON")
        case .named:
            return try named(json, name, recordClass: recordClass)
        }
    }

    /// A type the dictionary defines: an enumeration, a record type or a class (an object reference).
    func named(_ json: JSONValue, _ name: String, recordClass: FourCC?) throws -> AEValue {
        if let enumeration = dictionary.enumeration(named: name) {
            guard let text = json.stringValue ?? json["$enum"]?.stringValue else { throw mismatch("one of \(enumeration.enumerators.map(\.name))", json) }
            guard let code = RawTerm.code(in: text) ?? dictionary.enumeratorCode(named: text, inEnumeration: enumeration.name) else {
                throw HostError.invalidArguments("\"\(text)\" is not one of \(enumeration.enumerators.map(\.name).joined(separator: ", "))")
            }
            return .enumerated(code)
        }
        if let record = dictionary.recordType(named: name) {
            guard let object = json.objectValue else { throw mismatch("a \(name) record", json) }
            var fields: [AEField] = []
            for (key, value) in object.sorted(by: { $0.key < $1.key }) {
                guard let property = record.properties.first(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame }), let code = property.code else {
                    throw HostError.invalidArguments("\(name) has no field \"\(key)\"")
                }
                fields.append(AEField(code, try self.value(value, types: property.types)))
            }
            return .record(AERecord(fields: fields))
        }
        if dictionary.classDefinition(named: name) != nil {
            if json["insert"] != nil { return try parser.insertion(json) }
            if json["path"] != nil || json.arrayValue != nil { return .specifier(try parser.specifier(json)) }
            // Classes that are really values (TextEdit's rich `text`) also take plain JSON.
            return try parser.value(json)
        }
        return try parser.value(json)
    }

    func typedOnly(_ json: JSONValue, _ key: String) throws -> AEValue {
        guard let object = json.objectValue, object.count == 1, object[key] != nil else { throw mismatch("a string", json) }
        return try parser.value(json)
    }

    func mismatch(_ expected: String, _ json: JSONValue) -> HostError {
        HostError.invalidArguments("expected \(expected), got \(json.jsonString().prefix(60))")
    }
}
