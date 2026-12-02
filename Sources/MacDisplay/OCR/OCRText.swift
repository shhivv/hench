import Foundation

/// arc-cua's OCR text rules: how a reading is cleaned for display, normalized for matching, and judged.
public enum OCRText {
    /// Whitespace runs collapsed to one space and trimmed, cut to 240 characters (arc-cua's element name).
    public static func displayName(_ text: String) -> String {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Python slices by code point; cut the same way so names match arc-cua's.
        let scalars = collapsed.unicodeScalars
        guard scalars.count > 240 else { return collapsed }
        return String(String.UnicodeScalarView(scalars.prefix(240)))
    }

    /// Case-folded letters and digits, everything else one space (arc-cua's `_normalize_ocr_text`), so
    /// "Save…" matches "save" and OCR's stray punctuation does not stop a match.
    public static func normalized(_ text: String) -> String {
        mapped(text).text
    }

    /// The normalized text with, for each of its characters, the range of `text` it came from.
    static func mapped(_ text: String) -> (text: String, sources: [Range<String.Index>]) {
        var characters: [(Character, Range<String.Index>)] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            let character = text[index]
            let range = index..<next
            if character.isLetter || character.isNumber {
                for folded in String(character).folding(options: .caseInsensitive, locale: nil) { characters.append((folded, range)) }
            } else {
                characters.append((" ", range))
            }
            index = next
        }
        // Collapse runs of spaces and trim, as `" ".join(cleaned.split())` does.
        var output = ""
        var sources: [Range<String.Index>] = []
        var pendingSpace: Range<String.Index>?
        for (character, range) in characters {
            if character == " " {
                if !output.isEmpty, pendingSpace == nil { pendingSpace = range }
                continue
            }
            if let space = pendingSpace {
                output.append(" ")
                sources.append(space)
                pendingSpace = nil
            }
            output.append(character)
            sources.append(range)
        }
        return (output, sources)
    }

    /// Whether a reading looks like a text field's placeholder, so OCR offers TYPE_TEXT on it.
    public static func looksLikeTextInput(_ text: String) -> Bool {
        let normalized = normalized(text)
        guard !normalized.isEmpty else { return false }
        let compact = normalized.replacingOccurrences(of: " ", with: "")
        let hints = ["search", "find", "type here", "enter text", "enter name", "email", "password", "username", "message"]
        if hints.contains(where: normalized.contains) { return true }
        if ["whatdoyouwanttoplay", "whatdoyouwant", "wanttoplay", "entersomething"].contains(where: compact.contains) { return true }
        // Tolerates noisy readings of Spotify's search field, such as "What doyou want to plafP".
        return compact.contains("whatdo") && compact.contains("wantto") && compact.contains("pla")
    }

    /// A coarse place in the window ("bottom left") from a normalized center with a top-left origin.
    /// OCR text has no hierarchy; where it sits is its only context.
    public static func position(centerX: Double, centerY: Double) -> String {
        let row = centerY < 1.0 / 3 ? "top" : centerY < 2.0 / 3 ? "middle" : "bottom"
        let column = centerX < 1.0 / 3 ? "left" : centerX < 2.0 / 3 ? "center" : "right"
        return "\(row) \(column)"
    }
}
