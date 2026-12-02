import Carbon
import Foundation
import HostKit

/// Converts Apple Event descriptors to JSON results, naming codes through an app's dictionary.
///
/// Lists become arrays, records objects (keys named by the dictionary), text strings, numbers numbers,
/// dates ISO 8601 strings, files `file://` URL strings, and object specifiers
/// `{"specifier": "document 1", "path": [...]}`: readable text, plus a path callers can send straight back.
public struct DescriptorConverter: Sendable {
    public var naming: TermNaming

    /// Names classes, properties and constants through `naming`.
    public init(naming: TermNaming = StandardTerms.shared) { self.naming = naming }

    /// Any descriptor as JSON; object specifiers become text plus a path.
    public func json(_ descriptor: NSAppleEventDescriptor) -> JSONValue {
        let type = Descriptors.type(descriptor)
        switch type.string {
        case "null": return .null
        case "true": return .bool(true)
        case "fals": return .bool(false)
        case "bool": return .bool(descriptor.booleanValue)
        case "shor", "long", "comp", "ushr", "magn", "ucom", "sing", "doub", "ldbl", "kpid":
            return .number(descriptor.doubleValue)
        case "utxt", "utf8", "TEXT", "STXT", "itxt", "tstr", "ut16", "styl":
            return descriptor.stringValue.map(JSONValue.string) ?? .null
        case "ldt ", "isot":
            guard let date = descriptor.dateValue else { return .null }
            return .string(ISO8601DateFormatter().string(from: date))
        case "furl", "alis", "bmrk", "fsrf", "fss ":
            return descriptor.fileURLValue.map { .string($0.absoluteString) } ?? .null
        case "type":
            let code = FourCC(rawValue: descriptor.typeCodeValue)
            return code == .missingValue ? .null : .string(naming.classLabel(code))
        case "enum": return .string(naming.enumeratorLabel(FourCC(rawValue: descriptor.enumCodeValue)))
        case "list": return .array(items(descriptor).map(json))
        case "obj ", "insl":
            guard let specifier = specifier(descriptor) else { return opaque(descriptor) }
            return specifierJSON(specifier)
        default:
            if descriptor.isRecordDescriptor { return record(descriptor) }
            if let text = descriptor.coerce(toDescriptorType: DescType(typeUnicodeText))?.stringValue { return .string(text) }
            return opaque(descriptor)
        }
    }

    /// An object specifier or insertion location, decoded into the model; nil when it is neither.
    public func specifier(_ descriptor: NSAppleEventDescriptor) -> AEValue? {
        switch Descriptors.type(descriptor).string {
        case "obj ": return objectSpecifier(descriptor).map(AEValue.specifier)
        case "insl":
            guard let object = descriptor.forKeyword(FourCC.insertionObject.rawValue).flatMap(objectSpecifier),
                  let position = descriptor.forKeyword(FourCC.insertionPosition.rawValue).flatMap({ InsertionPosition(code: FourCC(rawValue: $0.enumCodeValue)) })
            else { return nil }
            return .insertion(position, object)
        default: return nil
        }
    }

    /// The JSON form of a specifier: its text and its path.
    public func specifierJSON(_ value: AEValue) -> JSONValue {
        let renderer = SpecifierRenderer(naming: naming)
        switch value {
        case .specifier(let specifier):
            return ["specifier": .string(renderer.text(specifier)), "path": .array(renderer.path(specifier))]
        case .insertion(let position, let object):
            return [
                "specifier": .string("\(position.rawValue) of \(renderer.text(object))"),
                "insert": .string(position.rawValue),
                "of": ["path": .array(renderer.path(object))],
            ]
        default:
            return renderer.valueJSON(value)
        }
    }

    // MARK: Pieces

    func items(_ descriptor: NSAppleEventDescriptor) -> [NSAppleEventDescriptor] {
        guard descriptor.numberOfItems > 0 else { return [] }
        return (1...descriptor.numberOfItems).compactMap { descriptor.atIndex($0) }
    }

    func record(_ descriptor: NSAppleEventDescriptor) -> JSONValue {
        var object: [String: JSONValue] = [:]
        guard descriptor.numberOfItems > 0 else { return .object(object) }
        for index in 1...descriptor.numberOfItems {
            let key = FourCC(rawValue: descriptor.keywordForDescriptor(at: index))
            guard let value = descriptor.atIndex(index) else { continue }
            if key == .userFields {
                let pairs = items(value)
                for pair in stride(from: 0, to: pairs.count - 1, by: 2) {
                    object[pairs[pair].stringValue ?? "field\(pair / 2)"] = json(pairs[pair + 1])
                }
            } else {
                object[naming.propertyLabel(key)] = json(value)
            }
        }
        return .object(object)
    }

    func opaque(_ descriptor: NSAppleEventDescriptor) -> JSONValue {
        ["type": .string(Descriptors.type(descriptor).string), "data": .string(descriptor.data.base64EncodedString())]
    }

    /// Decodes an object specifier record, or nil for anything else.
    func objectSpecifier(_ descriptor: NSAppleEventDescriptor) -> ObjectSpecifier? {
        switch Descriptors.type(descriptor).string {
        case "null": return .application
        case "exmn": return .examined
        case "obj ": break
        default: return nil
        }
        guard let want = descriptor.forKeyword(FourCC.desiredClass.rawValue).map({ FourCC(rawValue: $0.typeCodeValue) }),
              let form = descriptor.forKeyword(FourCC.keyForm.rawValue).map({ FourCC(rawValue: $0.enumCodeValue) }),
              let data = descriptor.forKeyword(FourCC.keyData.rawValue)
        else { return nil }
        let container = descriptor.forKeyword(FourCC.container.rawValue).flatMap(objectSpecifier) ?? .application
        if form == .property { return .property(FourCC(rawValue: data.typeCodeValue), of: container) }
        guard let key = elementKey(form: form, data: data) else { return nil }
        return .element(want, key, of: container)
    }

    func elementKey(form: FourCC, data: NSAppleEventDescriptor) -> ElementKey? {
        switch form {
        case .formIndex:
            if Descriptors.type(data) == .absoluteOrdinal {
                var code: UInt32 = 0
                (data.data as NSData).getBytes(&code, length: 4)
                return Ordinal(code: FourCC(rawValue: code)).map(ElementKey.ordinal)
            }
            return .index(Int(data.int32Value))
        case .formName: return .name(data.stringValue ?? "")
        case .formUniqueID: return .id(aeValue(data))
        case .formRange:
            guard let start = data.forKeyword(FourCC.rangeStart.rawValue).flatMap(boundaryIndex),
                  let stop = data.forKeyword(FourCC.rangeStop.rawValue).flatMap(boundaryIndex) else { return nil }
            return .range(start, stop)
        case .formTest: return testClause(data).map(ElementKey.test)
        case .formRelative: return .relative(FourCC(rawValue: data.enumCodeValue) == "next" ? .next : .previous)
        default: return nil
        }
    }

    func boundaryIndex(_ descriptor: NSAppleEventDescriptor) -> Int? {
        if Descriptors.type(descriptor) == .objectSpecifier { return descriptor.forKeyword(FourCC.keyData.rawValue).map { Int($0.int32Value) } }
        return Int(descriptor.int32Value)
    }

    func testClause(_ descriptor: NSAppleEventDescriptor) -> TestClause? {
        switch Descriptors.type(descriptor) {
        case .comparison:
            guard let op = descriptor.forKeyword(FourCC.comparisonOperator.rawValue).flatMap({ Comparison(code: FourCC(rawValue: $0.enumCodeValue)) }),
                  let left = descriptor.forKeyword(FourCC.object1.rawValue).flatMap(objectSpecifier),
                  let right = descriptor.forKeyword(FourCC.object2.rawValue) else { return nil }
            return .compare(left, op, aeValue(right))
        case .logical:
            guard let op = descriptor.forKeyword(FourCC.logicalOperator.rawValue).map({ FourCC(rawValue: $0.enumCodeValue) }),
                  let terms = descriptor.forKeyword(FourCC.logicalTerms.rawValue).map({ items($0).compactMap(testClause) }) else { return nil }
            switch op.string {
            case "AND ": return .and(terms)
            case "OR  ": return .or(terms)
            default: return terms.first.map(TestClause.not)
            }
        default: return nil
        }
    }

    /// A descriptor as the value model, for the right-hand side of tests and ids.
    func aeValue(_ descriptor: NSAppleEventDescriptor) -> AEValue {
        if let value = specifier(descriptor) { return value }
        switch json(descriptor) {
        case .null: return .missing
        case .bool(let value): return .bool(value)
        case .number(let value): return value.rounded() == value && abs(value) < 9e15 ? .integer(Int(value)) : .real(value)
        case .string(let value): return .text(value)
        default: return .text(json(descriptor).jsonString())
        }
    }
}
