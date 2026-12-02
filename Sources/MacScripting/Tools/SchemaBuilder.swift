import Foundation
import HostKit

/// JSON Schemas for sdef types, so generated tools say what each argument takes.
struct SchemaBuilder {
    let dictionary: ScriptingDictionary

    func inputSchema(_ command: ScriptingDictionary.Command) -> JSONValue {
        var properties: [String: JSONValue] = [:]
        var required: [String] = []
        for (key, parameter) in ScriptingTools.parameterKeys(command) where !parameter.hidden {
            var schema = self.schema(parameter.types, depth: 0)
            let label = parameter.name.map { "`\($0)`" } ?? "Direct parameter"
            let text = [label + ":", parameter.description].compactMap { $0 }.joined(separator: " ")
            schema = with(schema, description: text)
            properties[key] = schema
            if !parameter.optional { required.append(key) }
        }
        return ["type": "object", "properties": .object(properties), "required": .array(required.map(JSONValue.string)), "additionalProperties": false]
    }

    func schema(_ types: [ScriptingDictionary.TypeReference], depth: Int) -> JSONValue {
        // "document or tab": several object references take one specifier.
        if types.count > 1, types.allSatisfy({ !$0.isList && TypeCategory($0.name) == .named && dictionary.classDefinition(named: $0.name) != nil }) {
            return specifierSchema(types.map(\.name).joined(separator: " or "))
        }
        let schemas = types.map { schema($0, depth: depth) }
        switch schemas.count {
        case 0: return [:]
        case 1: return schemas[0]
        default:
            // Two class references ("document or tab") both take a specifier: one schema says it once.
            var unique: [JSONValue] = []
            for schema in schemas where !unique.contains(schema) { unique.append(schema) }
            return unique.count == 1 ? unique[0] : ["anyOf": .array(unique)]
        }
    }

    func schema(_ type: ScriptingDictionary.TypeReference, depth: Int) -> JSONValue {
        let base = self.base(type.name, depth: depth)
        return type.isList ? ["type": "array", "items": base] : base
    }

    func base(_ name: String, depth: Int) -> JSONValue {
        switch TypeCategory(name) {
        case .text: return ["type": "string"]
        case .integer: return ["type": "integer"]
        case .real, .number: return ["type": "number"]
        case .boolean: return ["type": "boolean"]
        case .date: return ["type": "string", "format": "date-time"]
        case .file: return ["type": "string", "description": "An absolute POSIX path or file:// URL."]
        case .record: return ["type": "object", "description": "A record: property names to values."]
        case .typeName:
            return ["type": "string", "description": "A class name.", "enum": .array(dictionary.classes.filter { !$0.hidden }.map { .string($0.name) })]
        case .specifier: return specifierSchema(nil)
        case .location: return ["anyOf": [insertionSchema(), specifierSchema(nil)]]
        case .any: return ["description": "Any value: text, number, boolean, list, record, or {\"path\": …} for an object."]
        case .list: return ["type": "array"]
        case .numbers(let count): return ["type": "array", "items": ["type": "number"], "minItems": .number(Double(count)), "maxItems": .number(Double(count))]
        case .unsupported: return ["description": "Raw data, which tools cannot pass."]
        case .named:
            if let enumeration = dictionary.enumeration(named: name) {
                return ["type": "string", "enum": .array(enumeration.enumerators.filter { !$0.hidden }.map { .string($0.name) })]
            }
            if let record = dictionary.recordType(named: name), depth < 2 {
                var properties: [String: JSONValue] = [:]
                for property in record.properties where !property.hidden {
                    properties[property.name] = with(schema(property.types, depth: depth + 1), description: property.description)
                }
                return ["type": "object", "properties": .object(properties)]
            }
            if let definition = dictionary.classDefinition(named: name) { return specifierSchema(definition.name) }
            return [:]
        }
    }

    /// {"path": [steps]} with each step's keys spelled out.
    func specifierSchema(_ className: String?) -> JSONValue {
        let classes = JSONValue.array(dictionary.classes.filter { !$0.hidden }.map { .string($0.name) })
        let step: JSONValue = [
            "type": "object",
            "properties": [
                "class": ["type": "string", "enum": classes], "property": ["type": "string"],
                "index": ["type": "integer", "description": "1-based; negative counts from the end."],
                "name": ["type": "string"], "id": [:], "every": ["type": "boolean"],
                "ordinal": ["type": "string", "enum": ["first", "last", "middle", "any"]],
                "range": ["type": "array", "items": ["type": "integer"], "minItems": 2, "maxItems": 2],
                "whose": ["type": "object", "description": "{\"property\": name, \"op\": equals|contains|begins_with|ends_with|greater_than|less_than|not_equals, \"value\": v}, or {\"and\": [...]}, {\"or\": [...]}, {\"not\": {...}}."],
                "relative": ["type": "string", "enum": ["next", "previous"]],
            ],
        ]
        let what = className.map { "A \($0) (or other object)" } ?? "An object"
        return [
            "type": "object",
            "description": .string("\(what), as a path from the application down: [{\"class\": \"window\", \"index\": 1}, {\"class\": \"tab\", \"index\": 2}] is tab 2 of window 1; end with {\"property\": name} for a property."),
            "properties": ["path": ["type": "array", "items": step]],
            "required": ["path"],
        ]
    }

    func insertionSchema() -> JSONValue {
        [
            "type": "object",
            "description": "Where to put new objects: {\"insert\": \"end\", \"of\": {\"path\": [...]}}.",
            "properties": ["insert": ["type": "string", "enum": ["beginning", "end", "before", "after"]], "of": specifierSchema(nil)],
            "required": ["insert", "of"],
        ]
    }

    func with(_ schema: JSONValue, description: String?) -> JSONValue {
        guard let description, !description.isEmpty, var object = schema.objectValue else { return schema }
        if let existing = object["description"]?.stringValue { object["description"] = .string(description + " " + existing) }
        else { object["description"] = .string(description) }
        return .object(object)
    }
}

/// How the builder and schemas treat an sdef type name.
enum TypeCategory: Equatable {
    case text, integer, real, number, boolean, date, file, record, typeName, specifier, location, any, list
    case numbers(Int)
    case unsupported
    /// A class, enumeration, record type or value type from the dictionary.
    case named

    init(_ name: String) {
        switch name.lowercased() {
        case "text", "string", "unicode text", "styled text", "international text", "rich text", "utf8 text", "utf-8 text": self = .text
        case "integer", "short integer", "long integer", "small integer", "unsigned integer", "double integer": self = .integer
        case "real", "double", "small real", "extended real", "float": self = .real
        case "number": self = .number
        case "boolean": self = .boolean
        case "date": self = .date
        case "file", "alias", "file url", "file specification", "file ref", "«class furl»": self = .file
        case "record": self = .record
        case "type", "type class", "class": self = .typeName
        case "specifier", "reference", "object", "object specifier": self = .specifier
        case "location specifier", "location reference", "insertion location": self = .location
        case "any", "anything": self = .any
        case "list": self = .list
        case "rectangle", "bounding rectangle": self = .numbers(4)
        case "point": self = .numbers(2)
        case "rgb color", "color": self = .numbers(3)
        case "data", "picture", "tiff picture", "rgb16 color", "rgb96 color": self = .unsupported
        default: self = .named
        }
    }
}
