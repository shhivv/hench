import Foundation
import HostKit

/// Binds an approval to one exact action. The hash covers the operation, its arguments, the target and the
/// element's semantic guard, so an approval cannot be replayed onto any other action.
public enum ActionHash {
    /// Bumped if the canonical form ever changes, so old approvals stop matching.
    static let version = 1

    /// SHA-256 (hex) of the canonical JSON: keys sorted, whole numbers without a fraction.
    public static func of(op: String, args: [String: JSONValue], target: PolicyTarget?, elementGuard: String?) -> String {
        HostHash.hex(canonical(op: op, args: args, target: target, elementGuard: elementGuard))
    }

    /// The canonical JSON text that is hashed.
    public static func canonical(op: String, args: [String: JSONValue], target: PolicyTarget?, elementGuard: String?) -> String {
        var targetValue: JSONValue = .null
        if let target {
            // The name is left out: it is localised and derived from the bundle id and pid.
            var fields: [String: JSONValue] = [:]
            if let bundleID = target.bundleID { fields["bundle_id"] = .string(bundleID) }
            if let pid = target.pid { fields["pid"] = .number(Double(pid)) }
            if let windowID = target.windowID { fields["window_id"] = .number(Double(windowID)) }
            targetValue = .object(fields)
        }
        let payload: JSONValue = [
            "v": .number(Double(version)),
            "op": .string(op),
            "args": .object(args),
            "target": targetValue,
            "element_guard": elementGuard.map(JSONValue.string) ?? .null,
        ]
        return payload.jsonString()
    }
}
