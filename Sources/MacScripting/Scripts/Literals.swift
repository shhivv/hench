import Foundation
import HostKit

/// Encodes values as AppleScript source, for the rare caller that must produce script text.
/// The output is always an expression that evaluates to exactly the input, whatever it contains:
/// quotes and backslashes are escaped, and every character AppleScript or a reader could misread
/// (controls, invisible format characters, line and paragraph separators, guillemets, curly quotes,
/// the continuation character ¬) leaves the quoted run and is written as `character id N`.
public enum AppleScriptLiteral {
    /// A string literal, such as `"say \"hi\"" & (character id 10) & "bye"`.
    public static func string(_ text: String) -> String {
        var pieces: [String] = []
        var run = ""
        var runOpen = false
        for scalar in text.unicodeScalars {
            if needsCharacterID(scalar, after: run.unicodeScalars.last) {
                if runOpen { pieces.append("\"\(run)\""); run = ""; runOpen = false }
                pieces.append("(character id \(scalar.value))")
                continue
            }
            runOpen = true
            switch scalar {
            case "\"": run += "\\\""
            case "\\": run += "\\\\"
            default: run.unicodeScalars.append(scalar)
            }
        }
        if runOpen { pieces.append("\"\(run)\"") }
        switch pieces.count {
        case 0: return "\"\""
        case 1: return pieces[0]
        default: return "(" + pieces.joined(separator: " & ") + ")"
        }
    }

    /// Characters that never appear raw inside a quoted run.
    static func needsCharacterID(_ scalar: Unicode.Scalar, after previous: Unicode.Scalar?) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned:
            return true
        case .nonspacingMark, .spacingMark, .enclosingMark:
            // A combining mark right after a quote or backslash would fuse with it into one character.
            return previous == nil || previous == "\"" || previous == "\\"
        case .spaceSeparator:
            return scalar != " "
        default:
            return lookalikes.contains(scalar)
        }
    }

    static let lookalikes: Set<Unicode.Scalar> = ["«", "»", "“", "”", "„", "‟", "¬", "\u{FEFF}"]

    /// A real number as AppleScript writes it, or nil for NaN and infinities.
    public static func real(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        if value.rounded() == value, abs(value) < 1e15 { return String(format: "%.1f", value) }
        return String(format: "%.17G", value)
    }
}

/// Encodes values as JavaScript (JXA) source. JSON is valid JavaScript once U+2028 and U+2029 are escaped,
/// so values go through `JSONEncoder` and come out as literals that evaluate to exactly the input.
public enum JavaScriptLiteral {
    /// A JavaScript string literal for `text`.
    public static func string(_ text: String) -> String { value(.string(text)) }

    /// Any JSON value as a JavaScript expression.
    public static func value(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Encoding a JSONValue never fails; the fallback keeps the signature non-throwing.
        let json = (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
        // Scalar by scalar: String search would miss a separator fused with a following combining mark.
        var escaped = String.UnicodeScalarView()
        for scalar in json.unicodeScalars {
            switch scalar {
            case "\u{2028}": escaped.append(contentsOf: "\\u2028".unicodeScalars)
            case "\u{2029}": escaped.append(contentsOf: "\\u2029".unicodeScalars)
            default: escaped.append(scalar)
            }
        }
        return String(escaped)
    }
}
