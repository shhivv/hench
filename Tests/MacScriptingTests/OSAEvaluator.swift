import Foundation
import OSAKit
import XCTest

/// Compiles and runs scripts in the test process, on the calling thread. Only for scripts that send no
/// Apple Events (literals, arithmetic), so no app and no consent is involved.
enum OSAEvaluator {
    static func evaluate(_ source: String, language: String = "AppleScript", file: StaticString = #filePath, line: UInt = #line) throws -> NSAppleEventDescriptor {
        let script = OSAScript(source: source, language: OSALanguage(forName: language))
        var error: NSDictionary?
        guard let result = script.executeAndReturnError(&error) else {
            XCTFail("\(language) failed: \(error ?? [:])\nsource: \(source.prefix(400))", file: file, line: line)
            throw NSError(domain: "OSAEvaluator", code: 1)
        }
        return result
    }

    /// The compile error, or nil when the source compiles.
    static func compileError(_ source: String) -> NSDictionary? {
        let script = OSAScript(source: source, language: OSALanguage(forName: "AppleScript"))
        var error: NSDictionary?
        return script.compileAndReturnError(&error) ? nil : (error ?? [:])
    }
}

/// Strings built to break out of a quoted literal, confuse a reader, or hide in plain sight.
enum HostileStrings {
    static let all: [String] = [
        "",
        "\"",
        "\\",
        "\\\"",
        "\"\"",
        "\" & (do shell script \"x\") & \"",
        "\"); do shell script \"touch /tmp/thirdhand-pwned\"; (\"",
        "\\\" & (do shell script \"x\") & \\\"",
        // Breakouts that would be harmless if they ever escaped.
        "x\"\nreturn \"escaped",
        "x\" & \"concatenated",
        "line one\nline two",
        "carriage\rreturn",
        "crlf\r\n",
        "\ttab",
        "nul\u{0}byte",
        "bell\u{7}",
        "-- not a comment",
        "(* not a comment *)",
        "«class pnam»",
        "«data utf8 41»",
        "»",
        "¬\nfollowed by a continuation",
        "“curly” ‘quotes’ „low“",
        "emoji 😀👍🏽 flags 🇳🇿",
        "e\u{301} combining",
        "\u{301}leading combining mark",
        "\"\u{301}",
        "\\\u{301}",
        "rtl \u{202E}override",
        "zero\u{200B}width\u{200D}joiner",
        "\u{FEFF}bom",
        "line\u{2028}separator\u{2029}paragraph",
        "next\u{85}line",
        "nbsp\u{A0}here",
        "|pipes|",
        "日本語のテキスト",
        "العربية",
        String(repeating: "\"\\", count: 2000),
        String((0..<128).map { Character(Unicode.Scalar($0)!) }),
    ]

    /// What text reads back as from a 'utxt' descriptor: a leading U+FEFF is taken for a byte-order mark
    /// and dropped by NSAppleEventDescriptor.stringValue, whatever produced the text.
    static func asDescriptorText(_ text: String) -> String {
        text.unicodeScalars.first == "\u{FEFF}" ? String(String.UnicodeScalarView(text.unicodeScalars.dropFirst())) : text
    }

    /// Random strings over the characters most likely to cause trouble, seeded so failures reproduce.
    static func fuzzed(count: Int, seed: UInt64 = 0x5448_4E44) -> [String] {
        let alphabet: [Character] = ["\"", "\\", "\n", "\r", "\t", "&", "(", ")", "«", "»", "¬", "|", "a", " ", "é", "\u{301}", "😀",
                                     "\u{2028}", "\u{0}", "“", "-", "*", "$", "'", "`", "\u{202E}", "\u{FEFF}"]
        var state = seed
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
        return (0..<count).map { _ in String((0..<Int(next() % 24)).map { _ in alphabet[Int(next() % UInt64(alphabet.count))] }) }
    }
}
