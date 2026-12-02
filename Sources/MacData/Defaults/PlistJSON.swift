import Foundation
import HostKit

/// Converts between property-list values (defaults, plist files) and `JSONValue`. Types JSON lacks are tagged
/// so they survive a round trip: `{"$data": "<base64>"}`, `{"$date": "<ISO 8601>"}` and, when asked,
/// `{"$real": n}` for a floating-point number with no fraction (so 2.0 is not restored as the integer 2).
public enum PlistJSON {
    public static let dataTag = "$data"
    public static let dateTag = "$date"
    public static let realTag = "$real"

    /// A property-list value as JSON. `preservingRealType` tags whole floating-point numbers, for exact undo.
    public static func json(from plist: Any, preservingRealType: Bool = false) -> JSONValue {
        switch plist {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            let value = number.doubleValue
            if preservingRealType, CFNumberIsFloatType(number), value.rounded() == value { return [realTag: .number(value)] }
            return .number(value)
        case let string as String:
            return .string(string)
        case let data as Data:
            return [dataTag: .string(data.base64EncodedString())]
        case let date as Date:
            return [dateTag: .string(ISOTime.string(date))]
        case let array as [Any]:
            return .array(array.map { json(from: $0, preservingRealType: preservingRealType) })
        case let dictionary as [String: Any]:
            return .object(dictionary.mapValues { json(from: $0, preservingRealType: preservingRealType) })
        default:
            return .string(String(describing: plist))
        }
    }

    /// JSON as a property-list value. Whole numbers become integers, other numbers reals; tagged objects become
    /// data, dates and reals. Property lists cannot hold null, so null is `invalid_arguments`.
    public static func plist(from json: JSONValue) throws -> Any {
        switch json {
        case .null:
            throw HostError.invalidArguments("Property lists cannot hold null")
        case .bool(let value):
            return NSNumber(value: value)
        case .number(let value):
            if value.rounded() == value, abs(value) < 9.2e18 { return NSNumber(value: Int64(value)) }
            return NSNumber(value: value)
        case .string(let value):
            return value
        case .array(let items):
            return try items.map(plist(from:))
        case .object(let object):
            if object.count == 1, let entry = object.first, let tagged = try tagged(entry.key, entry.value) { return tagged }
            return try object.mapValues(plist(from:))
        }
    }

    private static func tagged(_ tag: String, _ value: JSONValue) throws -> Any? {
        switch tag {
        case dataTag:
            guard let text = value.stringValue, let data = Data(base64Encoded: text) else {
                throw HostError.invalidArguments("\(dataTag) must be base64 text")
            }
            return data
        case dateTag:
            if let seconds = value.doubleValue { return Date(timeIntervalSince1970: seconds) }
            guard let text = value.stringValue, let date = ISOTime.date(text) else {
                throw HostError.invalidArguments("\(dateTag) must be an ISO 8601 date or seconds since 1970")
            }
            return date
        case realTag:
            guard let number = value.doubleValue else { throw HostError.invalidArguments("\(realTag) must be a number") }
            return NSNumber(value: number)
        default:
            return nil
        }
    }
}
