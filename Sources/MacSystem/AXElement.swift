import ApplicationServices
import AppKit
import Foundation
import HostKit

/// A thin, Sendable handle on an accessibility element with typed reads.
/// Every call is a cross-process message: set a messaging timeout on the app element first
/// (`setMessagingTimeout`), and read many attributes at once with `values(_:)`.
public struct AXElement: @unchecked Sendable, Hashable, CustomStringConvertible {
    public let raw: AXUIElement

    public init(_ raw: AXUIElement) { self.raw = raw }

    public static func application(_ pid: pid_t) -> AXElement { AXElement(AXUIElementCreateApplication(pid)) }
    public static var systemWide: AXElement { AXElement(AXUIElementCreateSystemWide()) }

    public static func == (lhs: AXElement, rhs: AXElement) -> Bool { CFEqual(lhs.raw, rhs.raw) }
    public func hash(into hasher: inout Hasher) { hasher.combine(CFHash(raw)) }
    public var description: String { "AXElement(\(role ?? "?") \(title ?? ""))" }

    // MARK: Messaging

    /// Seconds before a message to this element's app gives up (0 restores the system default of about 6 s).
    /// Set on the application element, it applies to all of that app's elements.
    public func setMessagingTimeout(_ seconds: Float) {
        AXUIElementSetMessagingTimeout(raw, seconds)
    }

    public var pid: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(raw, &pid) == .success ? pid : nil
    }

    // MARK: Reading

    /// One attribute's raw value, nil on any error. AXValues are left wrapped; use the typed readers.
    public func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(raw, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    /// One attribute, or the AX error that prevented reading it.
    public func read(_ attribute: String) -> Result<CFTypeRef?, AXFailure> {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(raw, attribute as CFString, &value)
        switch error {
        case .success: return .success(value)
        case .noValue, .attributeUnsupported: return .success(nil)
        default: return .failure(AXFailure(error, "read \(attribute)"))
        }
    }

    /// Several attributes in one message. Missing or failed attributes are left out.
    public func values(_ attributes: [String]) -> [String: CFTypeRef] {
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(raw, attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &result) == .success,
              let array = result as? [CFTypeRef], array.count == attributes.count else { return [:] }
        var values: [String: CFTypeRef] = [:]
        for (name, value) in zip(attributes, array) {
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { continue }
            if CFGetTypeID(value) == CFNullGetTypeID() { continue }
            values[name] = value
        }
        return values
    }

    public func string(_ attribute: String) -> String? { AXElement.string(value(attribute)) }
    public func bool(_ attribute: String) -> Bool? { AXElement.bool(value(attribute)) }
    public func number(_ attribute: String) -> Double? { (value(attribute) as? NSNumber)?.doubleValue }
    public func element(_ attribute: String) -> AXElement? { AXElement.element(value(attribute)) }
    public func elements(_ attribute: String) -> [AXElement] { AXElement.elements(value(attribute)) }

    public var role: String? { string(kAXRoleAttribute) }
    public var subrole: String? { string(kAXSubroleAttribute) }
    public var title: String? { string(kAXTitleAttribute) }
    public var children: [AXElement] { elements(kAXChildrenAttribute) }
    public var parent: AXElement? { element(kAXParentAttribute) }

    /// The element's frame in global screen coordinates (top-left origin).
    public var frame: Rect? {
        let values = values([kAXPositionAttribute, kAXSizeAttribute])
        return AXElement.rect(position: values[kAXPositionAttribute], size: values[kAXSizeAttribute])
    }

    public var attributeNames: [String] {
        var names: CFArray?
        guard AXUIElementCopyAttributeNames(raw, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    public var actionNames: [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(raw, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    public func isSettable(_ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(raw, attribute as CFString, &settable) == .success && settable.boolValue
    }

    /// The window-server id of a window element (private `_AXUIElementGetWindow`, exported by HIServices).
    public var windowID: UInt32? {
        typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
        guard let getWindow = PrivateAPI.symbol("_AXUIElementGetWindow", as: GetWindow.self) else { return nil }
        var id: UInt32 = 0
        return getWindow(raw, &id) == .success && id != 0 ? id : nil
    }

    /// The element at a global point, as accessibility hit-testing finds it.
    public func element(at point: Point) -> AXElement? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(raw, Float(point.x), Float(point.y), &found) == .success, let found else { return nil }
        return AXElement(found)
    }

    // MARK: Acting

    public func set(_ attribute: String, to value: CFTypeRef) throws {
        let error = AXUIElementSetAttributeValue(raw, attribute as CFString, value)
        guard error == .success else { throw AXFailure(error, "set \(attribute)") }
    }

    public func perform(_ action: String) throws {
        let error = AXUIElementPerformAction(raw, action as CFString)
        guard error == .success else { throw AXFailure(error, "perform \(action)") }
    }

    // MARK: Conversions

    public static func string(_ value: CFTypeRef?) -> String? {
        guard let value else { return nil }
        if let string = value as? String { return string }
        if let attributed = value as? NSAttributedString { return attributed.string }
        return nil
    }

    public static func bool(_ value: CFTypeRef?) -> Bool? {
        guard let value else { return nil }
        if CFGetTypeID(value) == CFBooleanGetTypeID() { return CFBooleanGetValue((value as! CFBoolean)) }
        return (value as? NSNumber)?.boolValue
    }

    public static func element(_ value: CFTypeRef?) -> AXElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXElement(value as! AXUIElement)
    }

    public static func elements(_ value: CFTypeRef?) -> [AXElement] {
        guard let array = value as? [CFTypeRef] else { return [] }
        return array.compactMap { element($0) }
    }

    public static func point(_ value: CFTypeRef?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    public static func size(_ value: CFTypeRef?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    public static func range(_ value: CFTypeRef?) -> CFRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
    }

    public static func rect(position: CFTypeRef?, size: CFTypeRef?) -> Rect? {
        guard let origin = point(position), let size = self.size(size) else { return nil }
        return Rect(x: origin.x, y: origin.y, width: size.width, height: size.height)
    }

    public static func axValue(_ point: CGPoint) -> AXValue? {
        var point = point
        return AXValueCreate(.cgPoint, &point)
    }

    public static func axValue(_ size: CGSize) -> AXValue? {
        var size = size
        return AXValueCreate(.cgSize, &size)
    }

    public static func axValue(_ range: CFRange) -> AXValue? {
        var range = range
        return AXValueCreate(.cfRange, &range)
    }

    /// An attribute value as JSON, for element values and metadata.
    public static func json(_ value: CFTypeRef?) -> JSONValue? {
        guard let value else { return nil }
        if let string = AXElement.string(value) { return .string(string) }
        if CFGetTypeID(value) == CFBooleanGetTypeID() { return .bool(CFBooleanGetValue((value as! CFBoolean))) }
        if let number = value as? NSNumber { return .number(number.doubleValue) }
        if let url = value as? URL { return .string(url.absoluteString) }
        if let point = point(value) { return ["x": .number(point.x), "y": .number(point.y)] }
        if let size = size(value) { return ["width": .number(size.width), "height": .number(size.height)] }
        if let range = range(value) { return ["location": .number(Double(range.location)), "length": .number(Double(range.length))] }
        return nil
    }
}

/// An accessibility call that failed.
public struct AXFailure: Error, CustomStringConvertible, Sendable {
    public let error: AXError
    public let operation: String

    public init(_ error: AXError, _ operation: String) { self.error = error; self.operation = operation }

    public var description: String { "\(operation) failed: \(AXFailure.name(error))" }

    /// The app is gone, or did not answer in time.
    public var isUnreachable: Bool { [.invalidUIElement, .cannotComplete, .notImplemented].contains(error) }

    public var hostError: HostError {
        switch error {
        case .apiDisabled: return HostError(.permissionDenied, "Accessibility is not granted to the host")
        case .invalidUIElement: return HostError(.staleState, "\(operation): the element no longer exists")
        case .cannotComplete: return HostError(.timeout, "\(operation): the app did not answer in time")
        case .actionUnsupported, .attributeUnsupported: return HostError(.unsupportedAction, description)
        default: return HostError(.internalError, description)
        }
    }

    public static func name(_ error: AXError) -> String {
        switch error {
        case .success: return "success"
        case .failure: return "failure"
        case .illegalArgument: return "illegalArgument"
        case .invalidUIElement: return "invalidUIElement"
        case .invalidUIElementObserver: return "invalidUIElementObserver"
        case .cannotComplete: return "cannotComplete"
        case .attributeUnsupported: return "attributeUnsupported"
        case .actionUnsupported: return "actionUnsupported"
        case .notificationUnsupported: return "notificationUnsupported"
        case .notImplemented: return "notImplemented"
        case .notificationAlreadyRegistered: return "notificationAlreadyRegistered"
        case .notificationNotRegistered: return "notificationNotRegistered"
        case .apiDisabled: return "apiDisabled"
        case .noValue: return "noValue"
        case .parameterizedAttributeUnsupported: return "parameterizedAttributeUnsupported"
        case .notEnoughPrecision: return "notEnoughPrecision"
        @unknown default: return "AXError(\(error.rawValue))"
        }
    }
}
