import Foundation
import HostKit
import XCTest
@testable import MacScripting

/// The literal encoders are the only path by which a caller's text reaches script source, so each
/// hostile string must evaluate back to itself exactly, and nothing in it may run.
final class LiteralTests: XCTestCase {
    func testAppleScriptStringsEvaluateToThemselves() throws {
        for text in HostileStrings.all + HostileStrings.fuzzed(count: 150) {
            let literal = AppleScriptLiteral.string(text)
            let result = try OSAEvaluator.evaluate("return \(literal)")
            XCTAssertEqual(result.stringValue, HostileStrings.asDescriptorText(text), "literal: \(literal.prefix(200))")
        }
    }

    func testLeadingByteOrderMarkIsKeptInTheScript() throws {
        // The descriptor drops a leading U+FEFF on the way out; inside the script it is there.
        let literal = AppleScriptLiteral.string("\u{FEFF}bom")
        XCTAssertEqual(try OSAEvaluator.evaluate("return id of character 1 of \(literal)").int32Value, 0xFEFF)
        XCTAssertEqual(try OSAEvaluator.evaluate("return length of \(literal)").int32Value, 4)
    }

    func testAppleScriptLiteralsKeepTrickyCharactersOutOfQuotes() {
        XCTAssertEqual(AppleScriptLiteral.string("plain"), "\"plain\"")
        XCTAssertEqual(AppleScriptLiteral.string("say \"hi\""), "\"say \\\"hi\\\"\"")
        XCTAssertEqual(AppleScriptLiteral.string("a\\b"), "\"a\\\\b\"")
        XCTAssertEqual(AppleScriptLiteral.string("a\nb"), "(\"a\" & (character id 10) & \"b\")")
        XCTAssertEqual(AppleScriptLiteral.string("\n"), "(character id 10)")
        XCTAssertEqual(AppleScriptLiteral.string(""), "\"\"")
        for text in HostileStrings.all {
            let literal = AppleScriptLiteral.string(text)
            for forbidden: Unicode.Scalar in ["\n", "\r", "\u{2028}", "\u{2029}", "\u{85}", "«", "»", "¬", "“", "”", "\u{0}", "\u{202E}"] {
                XCTAssertFalse(literal.unicodeScalars.contains(forbidden), "\(forbidden.value) left raw in \(literal.prefix(80))")
            }
        }
    }

    func testInjectionAttemptStaysText() throws {
        let marker = "/tmp/thirdhand-literal-\(UUID().uuidString)"
        let attack = "\" & (do shell script \"touch \(marker)\") & \""
        let result = try OSAEvaluator.evaluate("return \(AppleScriptLiteral.string(attack))")
        XCTAssertEqual(result.stringValue, attack)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "the shell command must not have run")
    }

    func testAppleScriptReals() throws {
        for value in [0.0, 1.0, -2.5, 1e20, 1.5e-7, 123_456_789.125, -0.000_1] {
            let literal = try XCTUnwrap(AppleScriptLiteral.real(value))
            XCTAssertEqual(try OSAEvaluator.evaluate("return \(literal)").doubleValue, value, accuracy: abs(value) * 1e-12, literal)
        }
        XCTAssertNil(AppleScriptLiteral.real(.infinity))
        XCTAssertNil(AppleScriptLiteral.real(.nan))
    }

    func testJavaScriptStringsEvaluateToThemselves() throws {
        for text in HostileStrings.all + HostileStrings.fuzzed(count: 100) where !text.contains("\u{0}") {
            let literal = JavaScriptLiteral.string(text)
            XCTAssertFalse(literal.unicodeScalars.contains("\u{2028}") || literal.unicodeScalars.contains("\u{2029}"), literal)
            let result = try OSAEvaluator.evaluate(literal, language: "JavaScript")
            XCTAssertEqual(result.stringValue, HostileStrings.asDescriptorText(text), "literal: \(literal.prefix(200))")
        }
    }

    func testJavaScriptValuesEvaluateToThemselves() throws {
        let value: JSONValue = ["text": "a\"b\\c\u{2028}", "list": [1, 2.5, true, "x"], "nested": ["k": "</script>"]]
        let result = try OSAEvaluator.evaluate("(" + JavaScriptLiteral.value(value) + ")", language: "JavaScript")
        XCTAssertEqual(DescriptorConverter().json(result), value)
    }
}
