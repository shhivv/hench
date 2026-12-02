import CoreFoundation
import Foundation
import HostKit

/// A caller's value made into what the control's current AXValue is (arc-cua's `_coerce_settable_ax_value`):
/// a date control takes a date or a time of day, a checkbox a boolean, a slider a number.
enum ValueCoercion {
    static func coerce(_ supplied: JSONValue, toMatch current: CFTypeRef?) throws -> CFTypeRef {
        guard let current else { return cf(supplied) }
        let type = CFGetTypeID(current)
        if type == CFDateGetTypeID() { return try date(supplied, current: current as! Date) as CFDate }
        if type == CFBooleanGetTypeID() { return try boolean(supplied) ? kCFBooleanTrue : kCFBooleanFalse }
        if type == CFNumberGetTypeID() {
            return CFNumberIsFloatType((current as! CFNumber)) ? try number(supplied) as CFNumber : try integer(supplied) as CFNumber
        }
        if type == CFStringGetTypeID() || current is NSAttributedString { return text(supplied) as CFString }
        return cf(supplied)
    }

    /// As Python's `str` would give it for the JSON types.
    static func text(_ value: JSONValue) -> String {
        switch value {
        case .string(let string): return string
        case .bool(let flag): return flag ? "True" : "False"
        case .number(let number): return value.intValue.map(String.init) ?? String(number)
        case .null: return "None"
        default: return value.jsonString()
        }
    }

    static func boolean(_ value: JSONValue) throws -> Bool {
        switch value {
        case .bool(let flag): return flag
        case .number(let number): return number != 0
        case .string(let string):
            let normalized = string.trimmingCharacters(in: .whitespaces).lowercased()
            if ["true", "yes", "on", "1", "enabled"].contains(normalized) { return true }
            if ["false", "no", "off", "0", "disabled"].contains(normalized) { return false }
            throw HostError.invalidArguments("Could not parse boolean value: \"\(string)\"")
        default: throw HostError.invalidArguments("Could not parse boolean value: \(value.jsonString())")
        }
    }

    static func integer(_ value: JSONValue) throws -> Int {
        switch value {
        case .number(let number) where number.isFinite: return Int(number)  // Truncated, as Python's int().
        case .bool(let flag): return flag ? 1 : 0
        case .string(let string):
            let trimmed = string.trimmingCharacters(in: .whitespaces)
            if let integer = Int(trimmed) { return integer }
            // A checkbox's value is the integer 0 or 1.
            if let flag = try? boolean(.string(trimmed)) { return flag ? 1 : 0 }
            throw HostError.invalidArguments("Could not parse integer value: \"\(string)\"")
        default: throw HostError.invalidArguments("Could not parse integer value: \(value.jsonString())")
        }
    }

    static func number(_ value: JSONValue) throws -> Double {
        switch value {
        case .number(let number): return number
        case .bool(let flag): return flag ? 1 : 0
        case .string(let string):
            if let number = Double(string.trimmingCharacters(in: .whitespaces)) { return number }
            throw HostError.invalidArguments("Could not parse numeric value: \"\(string)\"")
        default: throw HostError.invalidArguments("Could not parse numeric value: \(value.jsonString())")
        }
    }

    /// A time of day ("3:30 pm", "15:30") keeps the control's date; anything else is an ISO date or date-time.
    static func date(_ value: JSONValue, current: Date, timeZone: TimeZone = .current) throws -> Date {
        guard let text = value.stringValue else { throw HostError.invalidArguments("A date or time value must be a string") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if let (hour, minute) = timeOfDay(text) {
            var parts = calendar.dateComponents([.year, .month, .day], from: current)
            parts.hour = hour
            parts.minute = minute
            parts.second = 0
            if let date = calendar.date(from: parts) { return date }
        }
        if let date = isoDate(text, timeZone: timeZone) { return date }
        throw HostError.invalidArguments("Could not parse date/time value: \"\(text)\"")
    }

    /// "9", "9:05", "9:05 pm", "9pm", "21:05"; nil for anything else.
    static func timeOfDay(_ text: String) -> (Int, Int)? {
        let pattern = #"^(\d{1,2})(?::(\d{1,2}))?\s*([ap])?\.?m?\.?$"#
        let lowered = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: lowered, range: NSRange(lowered.startIndex..., in: lowered)) else { return nil }
        func group(_ index: Int) -> String? {
            Range(match.range(at: index), in: lowered).map { String(lowered[$0]) }
        }
        guard var hour = group(1).flatMap(Int.init) else { return nil }
        let minute = group(2).flatMap(Int.init) ?? 0
        guard minute <= 59 else { return nil }
        if let suffix = group(3) {
            guard (1...12).contains(hour) else { return nil }
            hour %= 12
            if suffix == "p" { hour += 12 }
        } else if !(0...23).contains(hour) {
            return nil
        }
        return (hour, minute)
    }

    /// The forms Python's `datetime.fromisoformat` reads; without a zone, the local one.
    static func isoDate(_ text: String, timeZone: TimeZone) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]] {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let date = formatter.date(from: trimmed) { return date }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss",
                       "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) { return date }
        }
        return nil
    }

    /// JSON as the matching CF type, for a control whose current value is unknown.
    static func cf(_ value: JSONValue) -> CFTypeRef {
        switch value {
        case .bool(let flag): return flag ? kCFBooleanTrue : kCFBooleanFalse
        case .number(let number): return (value.intValue.map { $0 as NSNumber } ?? number as NSNumber) as CFNumber
        case .string(let string): return string as CFString
        default: return value.jsonString() as CFString
        }
    }
}
