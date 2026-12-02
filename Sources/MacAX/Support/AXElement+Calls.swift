import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// Reads that keep the AX error, so a walk can tell an app that stopped answering from a missing attribute.
extension AXElement {
    /// The element with a messaging timeout. A timeout applies only to the object it is set on, not to other
    /// elements of the app (not even equal ones), so every element is given one before it is messaged.
    func timed(_ seconds: Float) -> AXElement {
        setMessagingTimeout(seconds)
        return self
    }

    /// Several attributes in one message. Missing ones are left out; a failure of the whole message is returned.
    func batch(_ attributes: [String]) -> Result<[String: CFTypeRef], AXFailure> {
        var result: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(raw, attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &result)
        guard error == .success else { return .failure(AXFailure(error, "read attributes")) }
        guard let array = result as? [CFTypeRef], array.count == attributes.count else {
            return .failure(AXFailure(.failure, "read attributes"))
        }
        var values: [String: CFTypeRef] = [:]
        for (name, value) in zip(attributes, array) {
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { continue }
            if CFGetTypeID(value) == CFNullGetTypeID() { continue }
            values[name] = value
        }
        return .success(values)
    }

    /// One attribute. A request the app refuses at once is tried a second time, since apps refuse briefly
    /// while busy (launching, unhiding, changing windows); one that waited out the timeout is not.
    func attribute(_ name: String) -> Result<CFTypeRef?, AXFailure> {
        for attempt in 1...2 {
            let started = HostClock.nowMs()
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(raw, name as CFString, &value)
            switch error {
            case .success: return .success(value)
            case .noValue, .attributeUnsupported: return .success(nil)
            case .cannotComplete where attempt == 1 && HostClock.nowMs() - started < 250:
                Thread.sleep(forTimeInterval: 0.05)
            default: return .failure(AXFailure(error, "read \(name)"))
            }
        }
        return .failure(AXFailure(.cannotComplete, "read \(name)"))
    }

    func actions() -> Result<[String], AXFailure> {
        var names: CFArray?
        let error = AXUIElementCopyActionNames(raw, &names)
        switch error {
        case .success: return .success((names as? [String]) ?? [])
        case .actionUnsupported, .attributeUnsupported, .noValue: return .success([])
        default: return .failure(AXFailure(error, "read actions"))
        }
    }

    func settable(_ attribute: String) -> Result<Bool, AXFailure> {
        var settable = DarwinBoolean(false)
        let error = AXUIElementIsAttributeSettable(raw, attribute as CFString, &settable)
        switch error {
        case .success: return .success(settable.boolValue)
        case .cannotComplete, .invalidUIElement, .apiDisabled: return .failure(AXFailure(error, "check \(attribute)"))
        default: return .success(false)
        }
    }

    /// Set an attribute, mapping the failure to a `HostError`.
    func write(_ attribute: String, _ value: CFTypeRef) throws {
        let error = AXUIElementSetAttributeValue(raw, attribute as CFString, value)
        guard error == .success else { throw AXFailure(error, "set \(attribute)").hostError }
    }

    /// Perform an action, mapping the failure to a `HostError`.
    func press(_ action: String) throws {
        let error = AXUIElementPerformAction(raw, action as CFString)
        guard error == .success else { throw AXFailure(error, "perform \(action)").hostError }
    }

    /// The attribute's value, nil on any error: for reads whose failure the caller treats as absence.
    func quick(_ name: String) -> CFTypeRef? { try? attribute(name).get() }
}
