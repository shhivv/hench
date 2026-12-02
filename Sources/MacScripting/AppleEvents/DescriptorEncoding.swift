import Carbon
import Foundation
import HostKit

extension AEValue {
    /// The value as an Apple Event descriptor.
    public func descriptor() throws -> NSAppleEventDescriptor {
        switch self {
        case .null: return .null()
        case .missing: return NSAppleEventDescriptor(typeCode: FourCC.missingValue.rawValue)
        case .bool(let value): return NSAppleEventDescriptor(boolean: value)
        case .integer(let value):
            if let small = Int32(exactly: value) { return NSAppleEventDescriptor(int32: small) }
            var wide = Int64(value)
            return try Descriptors.make(DescType(typeSInt64), bytes: &wide, length: 8)
        case .real(let value):
            guard value.isFinite else { throw HostError.invalidArguments("Apple Events cannot carry \(value)") }
            return NSAppleEventDescriptor(double: value)
        case .text(let value): return NSAppleEventDescriptor(string: value)
        case .date(let value): return NSAppleEventDescriptor(date: value)
        case .file(let url):
            guard url.isFileURL else { throw HostError.invalidArguments("\(url.absoluteString) is not a file URL") }
            return NSAppleEventDescriptor(fileURL: url)
        case .type(let code): return NSAppleEventDescriptor(typeCode: code.rawValue)
        case .enumerated(let code): return NSAppleEventDescriptor(enumCode: code.rawValue)
        case .list(let items):
            let list = NSAppleEventDescriptor.list()
            for item in items { list.insert(try item.descriptor(), at: 0) }
            return list
        case .record(let record): return try record.descriptor()
        case .specifier(let specifier): return try specifier.descriptor()
        case .insertion(let position, let object):
            return try Descriptors.record(FourCC.insertionLocation, [
                (.insertionObject, try object.descriptor()),
                (.insertionPosition, NSAppleEventDescriptor(enumCode: position.code.rawValue)),
            ])
        }
    }
}

extension AERecord {
    public func descriptor() throws -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        for field in fields { record.setDescriptor(try field.value.descriptor(), forKeyword: field.key.rawValue) }
        if !userFields.isEmpty {
            // AppleScript keeps user-labelled fields as one list of alternating labels and values.
            let list = NSAppleEventDescriptor.list()
            for field in userFields {
                list.insert(NSAppleEventDescriptor(string: field.label), at: 0)
                list.insert(try field.value.descriptor(), at: 0)
            }
            record.setDescriptor(list, forKeyword: FourCC.userFields.rawValue)
        }
        return record
    }
}

extension ObjectSpecifier {
    /// The specifier as an Apple Event object specifier record.
    public func descriptor() throws -> NSAppleEventDescriptor {
        switch self {
        case .application: return .null()
        case .examined: return try Descriptors.make(DescType(FourCC.examined.rawValue), bytes: nil, length: 0)
        case .property(let code, let container):
            return try Descriptors.objectSpecifier(
                want: FourCC.property, from: try container.descriptor(), form: FourCC.property,
                data: NSAppleEventDescriptor(typeCode: code.rawValue))
        case .element(let code, let key, let container):
            let (form, data) = try key.formAndData(elementClass: code)
            return try Descriptors.objectSpecifier(want: code, from: try container.descriptor(), form: form, data: data)
        }
    }
}

extension ElementKey {
    func formAndData(elementClass: FourCC) throws -> (FourCC, NSAppleEventDescriptor) {
        switch self {
        case .index(let index):
            guard index != 0, let index = Int32(exactly: index) else { throw HostError.invalidArguments("Element indexes start at 1 (or -1 for the last)") }
            return (.formIndex, NSAppleEventDescriptor(int32: index))
        case .name(let name): return (.formName, NSAppleEventDescriptor(string: name))
        case .id(let value): return (.formUniqueID, try value.descriptor())
        case .ordinal(let ordinal):
            var code = ordinal.code.rawValue
            return (.formIndex, try Descriptors.make(DescType(FourCC.absoluteOrdinal.rawValue), bytes: &code, length: 4))
        case .range(let start, let stop):
            let boundary = { (index: Int) throws -> NSAppleEventDescriptor in
                guard index != 0, let index = Int32(exactly: index) else { throw HostError.invalidArguments("Range bounds start at 1") }
                let container = try Descriptors.make(DescType(FourCC.currentContainer.rawValue), bytes: nil, length: 0)
                return try Descriptors.objectSpecifier(want: elementClass, from: container, form: .formIndex, data: NSAppleEventDescriptor(int32: index))
            }
            let range = try Descriptors.record(FourCC.formRange, [(.rangeStart, try boundary(start)), (.rangeStop, try boundary(stop))])
            return (.formRange, range)
        case .test(let clause): return (.formTest, try clause.descriptor())
        case .relative(let position): return (.formRelative, NSAppleEventDescriptor(enumCode: position.code.rawValue))
        }
    }
}

extension TestClause {
    public func descriptor() throws -> NSAppleEventDescriptor {
        switch self {
        case .compare(let left, let comparison, let right):
            return try Descriptors.record(FourCC.comparison, [
                (.comparisonOperator, NSAppleEventDescriptor(enumCode: comparison.code.rawValue)),
                (.object1, try left.descriptor()),
                (.object2, try right.descriptor()),
            ])
        case .and(let terms): return try Descriptors.logical("AND ", terms)
        case .or(let terms): return try Descriptors.logical("OR  ", terms)
        case .not(let term): return try Descriptors.logical("NOT ", [term])
        }
    }
}

extension AppleEventRequest {
    /// The event addressed to `target`, ready to send.
    public func descriptor(target: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: eventClass.rawValue, eventID: eventID.rawValue, targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        for parameter in parameters { event.setParam(try parameter.value.descriptor(), forKeyword: parameter.key.rawValue) }
        return event
    }
}

/// Building descriptors that NSAppleEventDescriptor has no initializer for.
enum Descriptors {
    static func make(_ type: DescType, bytes: UnsafeRawPointer?, length: Int) throws -> NSAppleEventDescriptor {
        guard let descriptor = NSAppleEventDescriptor(descriptorType: type, bytes: bytes, length: length) else {
            throw HostError.internalError("Could not build an Apple Event descriptor of type \(FourCC(rawValue: type))")
        }
        return descriptor
    }

    /// A record coerced to a record type such as 'obj ' or 'insl'; any record coerces to any record type.
    static func record(_ type: FourCC, _ fields: [(FourCC, NSAppleEventDescriptor)]) throws -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        for (key, value) in fields { record.setDescriptor(value, forKeyword: key.rawValue) }
        guard let typed = record.coerce(toDescriptorType: type.rawValue) else {
            throw HostError.internalError("Could not build an Apple Event record of type \(type)")
        }
        return typed
    }

    static func objectSpecifier(want: FourCC, from container: NSAppleEventDescriptor, form: FourCC, data: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        try record(.objectSpecifier, [
            (.desiredClass, NSAppleEventDescriptor(typeCode: want.rawValue)),
            (.container, container),
            (.keyForm, NSAppleEventDescriptor(enumCode: form.rawValue)),
            (.keyData, data),
        ])
    }

    static func logical(_ op: FourCC, _ terms: [TestClause]) throws -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        for term in terms { list.insert(try term.descriptor(), at: 0) }
        return try record(.logical, [(.logicalOperator, NSAppleEventDescriptor(enumCode: op.rawValue)), (.logicalTerms, list)])
    }

    /// The four-character type of a descriptor.
    static func type(_ descriptor: NSAppleEventDescriptor) -> FourCC { FourCC(rawValue: descriptor.descriptorType) }
}
