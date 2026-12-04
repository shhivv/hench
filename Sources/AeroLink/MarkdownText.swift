import Foundation

/// The markdown Hench writes, for places on the Mac that show its words: drawn where they can be (bold, italic, code,
/// links, lists as bullets, headings in bold), and as plain words where they can't, as in a notification.
public enum MarkdownText {
    /// Its words with their styles. Anything that doesn't parse (a half-written reply) stays as it was typed.
    public static func attributed(_ text: String) -> AttributedString {
        let prepared = blocksAsInline(text)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        return (try? AttributedString(markdown: prepared, options: options)) ?? AttributedString(prepared)
    }

    /// Its words alone, without the symbols.
    public static func plain(_ text: String) -> String {
        String(attributed(text).characters)
    }

    /// The block syntax that inline parsing leaves alone, written as what it means: a bullet for a list item, bold for
    /// a heading, the quote without its marker, code without its fences.
    static func blocksAsInline(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").compactMap { line -> String? in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { return nil }
            if let heading = line.firstMatch(of: #/^\s*#{1,6}\s+(.+?)\s*#*\s*$/#) { return "**\(heading.1)**" }
            if let item = line.firstMatch(of: #/^(\s*)[-*+]\s+(.*)$/#) { return "\(item.1)• \(item.2)" }
            if let quote = line.firstMatch(of: #/^>\s?(.*)$/#) { return String(quote.1) }
            return line
        }.joined(separator: "\n")
    }
}
