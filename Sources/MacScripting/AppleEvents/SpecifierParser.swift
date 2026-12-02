import Foundation
import HostKit

/// Reads object specifiers, `whose` tests and untyped values from structured JSON, resolving names
/// through an app's dictionary. Nothing here parses script text.
///
/// A specifier is a path from the application down:
/// `{"path": [{"class": "window", "index": 1}, {"class": "tab", "index": 2}, {"property": "URL"}]}` is
/// "URL of tab 2 of window 1". Each element step names a class and one way to pick: `index` (1-based,
/// negative from the end), `name`, `id`, `every: true`, `ordinal` (first, last, middle, any), `range`
/// ([from, to]), `whose` (a test) or `relative` (next, previous).
/// A test is `{"property": "subject", "op": "contains", "value": "X"}`, or `{"and": [...]}`, `{"or": [...]}`, `{"not": {...}}`.
public struct SpecifierParser: Sendable {
    public var naming: TermNaming

    /// Resolves class and property names through `naming`.
    public init(naming: TermNaming = StandardTerms.shared) { self.naming = naming }

    static let selectorKeys = ["index", "name", "id", "every", "ordinal", "range", "whose", "relative"]

    /// A specifier from `{"path": [...]}` (a result's `specifier` text alongside is ignored) or a bare array of steps.
    public func specifier(_ json: JSONValue) throws -> ObjectSpecifier {
        let steps: [JSONValue]
        if let array = json.arrayValue { steps = array }
        else if let path = json["path"]?.arrayValue { steps = path }
        else { throw HostError.invalidArguments("An object specifier is {\"path\": [steps]}, such as [{\"class\": \"document\", \"index\": 1}]") }
        var current = ObjectSpecifier.application
        var currentClass: FourCC? = "capp"
        for (index, step) in steps.enumerated() {
            guard let object = step.objectValue else { throw HostError.invalidArguments("path[\(index)] must be an object") }
            if let name = object["property"]?.stringValue {
                try expectOnly(["property"], in: object, at: index)
                guard let code = naming.resolveProperty(name, inClass: currentClass) else {
                    throw HostError.invalidArguments("path[\(index)]: no property \"\(name)\"\(currentClass.map { " in \(naming.classLabel($0))" } ?? "")")
                }
                current = .property(code, of: current)
                currentClass = naming.propertyClass(code, inClass: currentClass)
            } else if let name = object["class"]?.stringValue {
                try expectOnly(["class"] + SpecifierParser.selectorKeys, in: object, at: index)
                guard let code = naming.resolveClass(name) else { throw HostError.invalidArguments("path[\(index)]: no class \"\(name)\"") }
                current = .element(code, try key(object, elementClass: code, at: index), of: current)
                currentClass = code
            } else {
                throw HostError.invalidArguments("path[\(index)] needs \"class\" (an element) or \"property\"")
            }
        }
        return current
    }

    /// An insertion location from `{"insert": "end", "of": {"path": [...]}}`.
    public func insertion(_ json: JSONValue) throws -> AEValue {
        guard let position = json["insert"]?.stringValue.flatMap(InsertionPosition.init(rawValue:)) else {
            throw HostError.invalidArguments("insert must be beginning, end, before or after")
        }
        guard let of = json["of"] else { throw HostError.invalidArguments("An insertion location needs \"of\": a specifier") }
        return .insertion(position, try specifier(of))
    }

    func key(_ object: [String: JSONValue], elementClass: FourCC, at index: Int) throws -> ElementKey {
        let given = SpecifierParser.selectorKeys.filter { object[$0] != nil }
        guard given.count == 1, let selector = given.first, let value = object[selector] else {
            throw HostError.invalidArguments("path[\(index)] must pick elements one way: \(SpecifierParser.selectorKeys.joined(separator: ", "))")
        }
        switch selector {
        case "index":
            guard let number = value.intValue, number != 0 else { throw HostError.invalidArguments("path[\(index)].index must be a non-zero integer") }
            return .index(number)
        case "name":
            guard let name = value.stringValue else { throw HostError.invalidArguments("path[\(index)].name must be a string") }
            return .name(name)
        case "id": return .id(try self.value(value))
        case "every":
            guard value.boolValue == true else { throw HostError.invalidArguments("path[\(index)].every must be true") }
            return .ordinal(.every)
        case "ordinal":
            let text = value.stringValue?.lowercased()
            guard let ordinal = text == "some" ? .any : text.flatMap(Ordinal.init(rawValue:)) else {
                throw HostError.invalidArguments("path[\(index)].ordinal must be first, last, middle or any")
            }
            return .ordinal(ordinal)
        case "range":
            guard let bounds = value.arrayValue?.compactMap(\.intValue), bounds.count == 2, !bounds.contains(0) else {
                throw HostError.invalidArguments("path[\(index)].range must be [from, to], 1-based")
            }
            return .range(bounds[0], bounds[1])
        case "whose": return .test(try test(value, elementClass: elementClass))
        default:
            switch value.stringValue?.lowercased() {
            case "next", "after": return .relative(.next)
            case "previous", "before": return .relative(.previous)
            default: throw HostError.invalidArguments("path[\(index)].relative must be next or previous")
            }
        }
    }

    /// A `whose` test on elements of `elementClass`.
    public func test(_ json: JSONValue, elementClass: FourCC?) throws -> TestClause {
        guard let object = json.objectValue else { throw HostError.invalidArguments("A whose test must be an object") }
        if let terms = object["and"] ?? object["or"] {
            guard let array = terms.arrayValue, !array.isEmpty else { throw HostError.invalidArguments("and/or take a non-empty array of tests") }
            let clauses = try array.map { try test($0, elementClass: elementClass) }
            return object["and"] != nil ? .and(clauses) : .or(clauses)
        }
        if let term = object["not"] { return .not(try test(term, elementClass: elementClass)) }
        guard let opText = object["op"]?.stringValue else { throw HostError.invalidArguments("A whose test needs \"op\"") }
        let left: ObjectSpecifier
        if let leftPath = object["left"] {
            left = try specifier(leftPath)
        } else {
            let names = try Arguments(json).strings("property")
            guard !names.isEmpty else { throw HostError.invalidArguments("A whose test needs \"property\" (a name or a list of names)") }
            var chain = ObjectSpecifier.examined
            var chainClass = elementClass
            for name in names {
                guard let code = naming.resolveProperty(name, inClass: chainClass) else {
                    throw HostError.invalidArguments("whose: no property \"\(name)\"")
                }
                chain = .property(code, of: chain)
                chainClass = naming.propertyClass(code, inClass: chainClass)
            }
            left = chain
        }
        let right = try value(object["value"] ?? .null)
        let (comparison, negated) = try SpecifierParser.comparison(opText)
        let clause = TestClause.compare(left, comparison, right)
        return negated ? .not(clause) : clause
    }

    static func comparison(_ text: String) throws -> (Comparison, negated: Bool) {
        switch text.lowercased().replacingOccurrences(of: " ", with: "_") {
        case "equals", "=", "==", "is": return (.equals, false)
        case "not_equals", "!=", "is_not": return (.equals, true)
        case "contains": return (.contains, false)
        case "does_not_contain", "not_contains": return (.contains, true)
        case "begins_with", "starts_with": return (.beginsWith, false)
        case "ends_with": return (.endsWith, false)
        case "greater_than", ">": return (.greaterThan, false)
        case "greater_than_or_equal", ">=": return (.greaterThanOrEqual, false)
        case "less_than", "<": return (.lessThan, false)
        case "less_than_or_equal", "<=": return (.lessThanOrEqual, false)
        default: throw HostError.invalidArguments("Unknown comparison \(text): use equals, not_equals, contains, does_not_contain, begins_with, ends_with, greater_than, less_than…")
        }
    }

    /// An untyped JSON value: strings are text, whole numbers integers, objects records, `{"path": …}` a specifier,
    /// `{"insert": …}` an insertion location; `{"$date": iso}`, `{"$file": path}`, `{"$class": name}` and
    /// `{"$enum": name}` say a type JSON cannot. Record keys are property names of `recordClass` when given,
    /// and unknown keys then fail; without it they become user-labelled fields.
    public func value(_ json: JSONValue, recordClass: FourCC? = nil) throws -> AEValue {
        switch json {
        case .null: return .missing
        case .bool(let value): return .bool(value)
        case .number(let value):
            if let int = json.intValue { return .integer(int) }
            return .real(value)
        case .string(let value): return .text(value)
        case .array(let items): return .list(try items.map { try self.value($0) })
        case .object(let object):
            if object["path"] != nil { return .specifier(try specifier(json)) }
            if object["insert"] != nil { return try insertion(json) }
            if let typed = try typedValue(object) { return typed }
            return .record(try record(object, recordClass: recordClass))
        }
    }

    func typedValue(_ object: [String: JSONValue]) throws -> AEValue? {
        guard object.count == 1, let (key, value) = object.first, key.hasPrefix("$") else { return nil }
        guard let text = value.stringValue else { throw HostError.invalidArguments("\(key) takes a string") }
        switch key {
        case "$date": return .date(try SpecifierParser.date(text))
        case "$file": return .file(try SpecifierParser.fileURL(text))
        case "$class":
            guard let code = naming.resolveClass(text) else { throw HostError.invalidArguments("No class \"\(text)\"") }
            return .type(code)
        case "$enum":
            guard let code = RawTerm.code(in: text) ?? naming.enumeratorCode(named: text, inEnumeration: nil) else {
                throw HostError.invalidArguments("No enumerator \"\(text)\"")
            }
            return .enumerated(code)
        default: throw HostError.invalidArguments("Unknown typed value \(key): use $date, $file, $class or $enum")
        }
    }

    func record(_ object: [String: JSONValue], recordClass: FourCC?) throws -> AERecord {
        var record = AERecord()
        for (key, json) in object.sorted(by: { $0.key < $1.key }) {
            if let code = naming.resolveProperty(key, inClass: recordClass) {
                record.fields.append(AEField(code, try value(json, recordClass: naming.propertyClass(code, inClass: recordClass))))
            } else if let recordClass {
                throw HostError.invalidArguments("\(naming.classLabel(recordClass)) has no property \"\(key)\"")
            } else {
                record.userFields.append(AEUserField(key, try value(json)))
            }
        }
        return record
    }

    func expectOnly(_ keys: [String], in object: [String: JSONValue], at index: Int) throws {
        let extra = Set(object.keys).subtracting(keys)
        guard extra.isEmpty else { throw HostError.invalidArguments("path[\(index)] has unknown keys: \(extra.sorted().joined(separator: ", "))") }
    }

    static func date(_ text: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds], [.withFullDate]] {
            formatter.formatOptions = options
            if let date = formatter.date(from: text) { return date }
        }
        throw HostError.invalidArguments("\(text) is not an ISO 8601 date, such as 2026-01-31T09:00:00Z")
    }

    static func fileURL(_ text: String) throws -> URL {
        if text.hasPrefix("file://"), let url = URL(string: text), url.isFileURL { return url }
        let path = (text as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { throw HostError.invalidArguments("\(text) is not an absolute path or file URL") }
        return URL(fileURLWithPath: path)
    }
}
