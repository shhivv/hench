import Foundation

/// Consequential controls. A task opts into a category with `allowed_risks`; otherwise the host refuses
/// to activate a control whose label names one (arc-cua's safety rules).
public enum RiskCategory: String, Codable, CaseIterable, Sendable {
    case delete, send, purchase, close

    public var phrases: [String] {
        switch self {
        case .delete: return ["delete", "remove", "erase", "trash", "discard", "clear all", "empty trash", "permanently"]
        case .send: return ["send", "post", "publish", "share", "reply all", "forward", "tweet"]
        case .purchase:
            // What checkout buttons say, so the last step of a purchase always waits for them (and Face ID).
            return ["buy", "purchase", "pay", "checkout", "check out", "place order", "order now", "subscribe",
                    "donate", "confirm payment", "confirm order", "complete order", "submit order", "place your order",
                    "register domain", "renew", "upgrade", "start subscription", "start trial", "start free trial",
                    "add funds", "top up"]
        case .close:
            return ["close", "quit", "exit", "sign out", "log out", "logout", "shut down", "restart", "uninstall"]
        }
    }

    /// Categories whose phrases appear as whole words in a label.
    public static func of(label: String) -> Set<RiskCategory> {
        guard !label.isEmpty else { return [] }
        var found: Set<RiskCategory> = []
        for category in allCases {
            for phrase in category.phrases where RiskCategory.containsWord(label, phrase) {
                found.insert(category)
                break
            }
        }
        return found
    }

    static func containsWord(_ text: String, _ phrase: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: phrase)
        return text.range(of: "\\b\(escaped)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
}

public enum Redaction {
    public static let placeholder = "[secret]"

    /// Replace every occurrence of a secret in strings nested anywhere in the value. Longest secrets first,
    /// so one secret containing another is replaced whole.
    public static func redact(_ value: JSONValue, secrets: [String]) -> JSONValue {
        let secrets = secrets.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        guard !secrets.isEmpty else { return value }
        return redactSorted(value, secrets)
    }

    public static func redact(_ text: String, secrets: [String]) -> String {
        var text = text
        for secret in secrets.filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            text = text.replacingOccurrences(of: secret, with: placeholder)
        }
        return text
    }

    private static func redactSorted(_ value: JSONValue, _ secrets: [String]) -> JSONValue {
        switch value {
        case .string(var text):
            for secret in secrets { text = text.replacingOccurrences(of: secret, with: placeholder) }
            return .string(text)
        case .array(let items): return .array(items.map { redactSorted($0, secrets) })
        case .object(let object): return .object(object.mapValues { redactSorted($0, secrets) })
        default: return value
        }
    }
}
