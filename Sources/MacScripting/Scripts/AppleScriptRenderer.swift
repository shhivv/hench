import Foundation
import HostKit

/// Renders an Apple Event request as AppleScript, for audit logs, previews, and callers that must hand a
/// script to something else. Raw syntax (`«event corecrel»`, `«class docu»`) needs no app terminology,
/// codes must be plain ASCII, and every value goes through a literal encoder: text through
/// `AppleScriptLiteral`, dates and files as hex `«data …»`. Sending the request itself is still safer.
public struct AppleScriptRenderer: Sendable {
    /// Renders with raw codes, so no dictionary is needed.
    public init() {}

    /// A complete script: the command inside `tell application id "…"` when a bundle id is given.
    public func script(_ request: AppleEventRequest, bundleID: String?) throws -> String {
        let command = try self.command(request)
        guard let bundleID else { return command }
        return "tell application id \(AppleScriptLiteral.string(bundleID))\n\t\(command)\nend tell"
    }

    /// The command alone: `«event corecrel» given «class kocl»:«class docu», …`.
    public func command(_ request: AppleEventRequest) throws -> String {
        var text = "«event \(try code(request.eventClass))\(try code(request.eventID))»"
        if let direct = request.parameters.first(where: { $0.key == .directObject }) { text += " " + (try value(direct.value)) }
        let labelled = request.parameters.filter { $0.key != .directObject }
        if !labelled.isEmpty {
            text += " given " + (try labelled.map { "«class \(try code($0.key))»:\(try value($0.value))" }.joined(separator: ", "))
        }
        return text
    }

    /// A value as an AppleScript literal.
    public func value(_ value: AEValue) throws -> String {
        switch value {
        case .null: return "null"
        case .missing: return "missing value"
        case .bool(let bool): return bool ? "true" : "false"
        case .integer(let int): return String(int)
        case .real(let real):
            guard let text = AppleScriptLiteral.real(real) else { throw HostError.invalidArguments("AppleScript cannot write \(real)") }
            return text
        case .text(let text): return AppleScriptLiteral.string(text)
        case .date, .file:
            // The descriptor's own bytes, as hex: nothing in them is ever read as source.
            let descriptor = try value.descriptor()
            let hex = descriptor.data.map { String(format: "%02X", $0) }.joined()
            return "«data \(try code(FourCC(rawValue: descriptor.descriptorType)))\(hex)»"
        case .type(let type): return "«class \(try code(type))»"
        case .enumerated(let enumerator): return "«constant ****\(try code(enumerator))»"
        case .list(let items): return "{" + (try items.map(self.value).joined(separator: ", ")) + "}"
        case .record(let record):
            var fields = try record.fields.map { "«class \(try code($0.key))»:\(try self.value($0.value))" }
            fields += try record.userFields.map { "|\(try label($0.label))|:\(try self.value($0.value))" }
            return "{" + fields.joined(separator: ", ") + "}"
        case .specifier(let specifier): return try self.specifier(specifier)
        case .insertion(let position, let object):
            let target = try specifier(object)
            switch position {
            case .beginning, .end: return "(\(position.rawValue) of \(target))"
            case .before, .after: return "(\(position.rawValue) \(target))"
            }
        }
    }

    /// An object specifier as AppleScript.
    public func specifier(_ specifier: ObjectSpecifier) throws -> String {
        switch specifier {
        case .application, .examined: return "it"
        case .property(let property, let container):
            let name = "«property \(try code(property))»"
            switch container {
            case .application, .examined: return name
            default: return "\(name) of \(try self.specifier(container))"
            }
        case .element(let element, let key, let container):
            let cls = "«class \(try code(element))»"
            let phrase: String
            switch key {
            case .index(let index): phrase = "\(cls) \(index)"
            case .name(let name): phrase = "\(cls) named \(AppleScriptLiteral.string(name))"
            case .id(let id): phrase = "\(cls) id \(try value(id))"
            case .ordinal(.every): phrase = "every \(cls)"
            case .ordinal(.any): phrase = "some \(cls)"
            case .ordinal(let ordinal): phrase = "\(ordinal.rawValue) \(cls)"
            case .range(let start, let stop): phrase = "\(cls) \(start) thru \(stop)"
            case .test(let clause): phrase = "(every \(cls) whose \(try test(clause)))"
            case .relative(let position): return "(\(cls) \(position == .next ? "after" : "before") \(try self.specifier(container)))"
            }
            if case .application = container { return phrase }
            return "\(phrase) of \(try self.specifier(container))"
        }
    }

    func test(_ clause: TestClause) throws -> String {
        switch clause {
        case .compare(let left, let comparison, let right):
            let op: String
            switch comparison {
            case .equals: op = "="
            case .contains: op = "contains"
            case .beginsWith: op = "begins with"
            case .endsWith: op = "ends with"
            case .greaterThan: op = ">"
            case .greaterThanOrEqual: op = ">="
            case .lessThan: op = "<"
            case .lessThanOrEqual: op = "<="
            }
            return "(\(try specifier(left)) \(op) \(try value(right)))"
        case .and(let terms): return "(" + (try terms.map(test).joined(separator: " and ")) + ")"
        case .or(let terms): return "(" + (try terms.map(test).joined(separator: " or ")) + ")"
        case .not(let term): return "(not \(try test(term)))"
        }
    }

    /// Codes go inside «…» verbatim, so only printable ASCII is allowed (no » can end the term early).
    func code(_ code: FourCC) throws -> String {
        guard code.isPlainASCII else { throw HostError.unsupported("The code \(code.hex) cannot be written in AppleScript; send the event instead") }
        return code.string
    }

    /// User record labels go between bars, where a bar or backslash would end or escape the label.
    func label(_ text: String) throws -> String {
        guard !text.isEmpty, !text.contains("|"), !text.contains("\\"),
              text.unicodeScalars.allSatisfy({ !AppleScriptLiteral.needsCharacterID($0, after: "a") }) else {
            throw HostError.unsupported("The record label \(text.debugDescription) cannot be written in AppleScript; send the event instead")
        }
        return text
    }
}
