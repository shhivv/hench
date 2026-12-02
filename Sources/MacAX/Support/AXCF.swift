import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// Conversions from raw attribute values, as arc-cua reads them.
enum AXCF {
    static func string(_ value: CFTypeRef?) -> String? { AXElement.string(value) }
    static func bool(_ value: CFTypeRef?) -> Bool? { AXElement.bool(value) }
    static func element(_ value: CFTypeRef?) -> AXElement? { AXElement.element(value) }
    static func elements(_ value: CFTypeRef?) -> [AXElement] { AXElement.elements(value) }

    static func number(_ value: CFTypeRef?) -> Double? {
        guard let value, !isBoolean(value) else { return nil }
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = string(value) { return Double(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    static func isBoolean(_ value: CFTypeRef) -> Bool { CFGetTypeID(value) == CFBooleanGetTypeID() }

    /// Bounds from AXPosition and AXSize; nil when either is missing or the size is empty, as arc treats them.
    static func bounds(position: CFTypeRef?, size: CFTypeRef?) -> Rect? {
        guard let rect = AXElement.rect(position: position, size: size), rect.width > 0, rect.height > 0 else { return nil }
        return rect
    }

    /// An element's value as the snapshot shows it: text, numbers and booleans as they are; anything else as
    /// short text, or nothing when it is an opaque accessibility object.
    static func coerceValue(_ value: CFTypeRef?) -> JSONValue? {
        guard let value else { return nil }
        if isBoolean(value) { return .bool(CFBooleanGetValue((value as! CFBoolean))) }
        if let text = string(value) { return .string(text) }
        if let number = value as? NSNumber { return .number(number.doubleValue) }
        if let url = value as? URL { return shortText(url.absoluteString) }
        if let date = value as? Date { return shortText(String(describing: date)) }
        if CFGetTypeID(value) == AXValueGetTypeID() || CFGetTypeID(value) == AXUIElementGetTypeID() { return nil }
        return shortText(String(describing: value))
    }

    private static func shortText(_ text: String) -> JSONValue? {
        text.count <= 300 && !text.hasPrefix("<AX") ? .string(text) : nil
    }

    /// arc's value_type metadata.
    static func valueKind(_ value: CFTypeRef?) -> String? {
        guard let value else { return nil }
        if isBoolean(value) { return "boolean" }
        if string(value) != nil { return "text" }
        if let number = value as? NSNumber {
            return CFNumberIsFloatType(number as CFNumber) ? "number" : "integer"
        }
        if value is Date { return "date_time" }
        return String(describing: CFCopyTypeIDDescription(CFGetTypeID(value)) as String)
    }

    static func cf(_ value: Bool) -> CFBoolean { value ? kCFBooleanTrue : kCFBooleanFalse }
}
