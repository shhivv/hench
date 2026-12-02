import Foundation
import HostKit

/// Renders object specifiers as AppleScript-like text ("tab 2 of window id 7") and as JSON paths that
/// `SpecifierParser` reads back.
struct SpecifierRenderer {
    let naming: TermNaming

    func text(_ specifier: ObjectSpecifier) -> String {
        switch specifier {
        case .application: return "application"
        case .examined: return "it"
        case .property(let code, let container):
            let name = naming.propertyLabel(code)
            switch container {
            case .application, .examined: return name
            default: return "\(name) of \(text(container))"
            }
        case .element(let code, let key, let container):
            let single = naming.classLabel(code)
            let phrase: String
            switch key {
            case .index(let index): phrase = "\(single) \(index)"
            case .name(let name): phrase = "\(single) \(AppleScriptLiteral.string(name))"
            case .id(let value): phrase = "\(single) id \(valueText(value))"
            case .ordinal(.every): phrase = "every \(single)"
            case .ordinal(.any): phrase = "some \(single)"
            case .ordinal(let ordinal): phrase = "\(ordinal.rawValue) \(single)"
            case .range(let start, let stop): phrase = "\(naming.pluralLabel(code)) \(start) thru \(stop)"
            case .test(let clause): phrase = "every \(single) whose \(testText(clause))"
            case .relative(let position):
                // "window after window 1": relative elements name their neighbour instead of a container.
                return "\(single) \(position == .next ? "after" : "before") \(text(container))"
            }
            if case .application = container { return phrase }
            return "\(phrase) of \(text(container))"
        }
    }

    func testText(_ clause: TestClause) -> String {
        switch clause {
        case .compare(let left, let comparison, let right): return "\(text(left)) \(comparison.phrase) \(valueText(right))"
        case .and(let terms): return terms.map { "(\(testText($0)))" }.joined(separator: " and ")
        case .or(let terms): return terms.map { "(\(testText($0)))" }.joined(separator: " or ")
        case .not(let term): return "not (\(testText(term)))"
        }
    }

    func valueText(_ value: AEValue) -> String {
        switch value {
        case .null: return "null"
        case .missing: return "missing value"
        case .bool(let value): return value ? "true" : "false"
        case .integer(let value): return String(value)
        case .real(let value): return String(value)
        case .text(let value): return AppleScriptLiteral.string(value)
        case .date(let date): return "date \(AppleScriptLiteral.string(ISO8601DateFormatter().string(from: date)))"
        case .file(let url): return "POSIX file \(AppleScriptLiteral.string(url.path))"
        case .type(let code): return naming.classLabel(code)
        case .enumerated(let code): return naming.enumeratorLabel(code)
        case .list(let items): return "{" + items.map(valueText).joined(separator: ", ") + "}"
        case .record(let record):
            let fields = record.fields.map { "\(naming.propertyLabel($0.key)):\(valueText($0.value))" }
                + record.userFields.map { "|\($0.label)|:\(valueText($0.value))" }
            return "{" + fields.joined(separator: ", ") + "}"
        case .specifier(let specifier): return text(specifier)
        case .insertion(let position, let object): return "\(position.rawValue) of \(text(object))"
        }
    }

    // MARK: JSON paths

    /// Steps from the application down: [{"class": "window", "index": 1}, {"class": "tab", "index": 2}].
    func path(_ specifier: ObjectSpecifier) -> [JSONValue] {
        switch specifier {
        case .application, .examined: return []
        case .property(let code, let container):
            return path(container) + [["property": .string(naming.propertyLabel(code))]]
        case .element(let code, let key, let container):
            var step: [String: JSONValue] = ["class": .string(naming.classLabel(code))]
            switch key {
            case .index(let index): step["index"] = .number(Double(index))
            case .name(let name): step["name"] = .string(name)
            case .id(let value): step["id"] = valueJSON(value)
            case .ordinal(.every): step["every"] = true
            case .ordinal(let ordinal): step["ordinal"] = .string(ordinal.rawValue)
            case .range(let start, let stop): step["range"] = [.number(Double(start)), .number(Double(stop))]
            case .test(let clause): step["whose"] = testJSON(clause)
            case .relative(let position): step["relative"] = .string(position.rawValue)
            }
            return path(container) + [.object(step)]
        }
    }

    func testJSON(_ clause: TestClause) -> JSONValue {
        switch clause {
        case .compare(let left, let comparison, let right):
            var object: [String: JSONValue] = ["op": .string(comparison.rawValue), "value": valueJSON(right)]
            if let names = examinedProperties(left) {
                object["property"] = names.count == 1 ? .string(names[0]) : .array(names.map(JSONValue.string))
            } else {
                object["left"] = ["path": .array(path(left))]
            }
            return .object(object)
        case .and(let terms): return ["and": .array(terms.map(testJSON))]
        case .or(let terms): return ["or": .array(terms.map(testJSON))]
        case .not(let term): return ["not": testJSON(term)]
        }
    }

    /// ["document", "name"] for `name of document of it`, nil when the chain does not start at `it`.
    func examinedProperties(_ specifier: ObjectSpecifier) -> [String]? {
        switch specifier {
        case .examined: return []
        case .property(let code, let container): return examinedProperties(container).map { $0 + [naming.propertyLabel(code)] }
        default: return nil
        }
    }

    func valueJSON(_ value: AEValue) -> JSONValue {
        switch value {
        case .null, .missing: return .null
        case .bool(let value): return .bool(value)
        case .integer(let value): return .number(Double(value))
        case .real(let value): return .number(value)
        case .text(let value): return .string(value)
        case .date(let date): return ["$date": .string(ISO8601DateFormatter().string(from: date))]
        case .file(let url): return ["$file": .string(url.path)]
        case .type(let code): return ["$class": .string(naming.classLabel(code))]
        case .enumerated(let code): return ["$enum": .string(naming.enumeratorLabel(code))]
        case .list(let items): return .array(items.map(valueJSON))
        case .record(let record):
            var object: [String: JSONValue] = [:]
            for field in record.fields { object[naming.propertyLabel(field.key)] = valueJSON(field.value) }
            for field in record.userFields { object[field.label] = valueJSON(field.value) }
            return .object(object)
        case .specifier(let specifier): return ["path": .array(path(specifier))]
        case .insertion(let position, let object): return ["insert": .string(position.rawValue), "of": ["path": .array(path(object))]]
        }
    }
}
