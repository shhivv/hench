import Foundation
import HostKit
import XCTest
@testable import MacScripting

final class ToolGenerationTests: XCTestCase {
    lazy var textEdit = try! SdefParserTests.dictionary(SdefFixtures.textEdit)
    lazy var safari = try! SdefParserTests.dictionary(SdefFixtures.safari)
    lazy var finder = try! SdefParserTests.dictionary(SdefFixtures.finder)

    func tool(_ name: String, in tools: [ScriptingTool]) throws -> ScriptingTool {
        try XCTUnwrap(tools.first { $0.name == name }, "no tool \(name) in \(tools.map(\.name))")
    }

    func testNames() {
        XCTAssertEqual(ScriptingTools.snakeCase("do JavaScript"), "do_javascript")
        XCTAssertEqual(ScriptingTools.snakeCase("with properties"), "with_properties")
        XCTAssertEqual(ScriptingTools.snakeCase("  Crème -- brûlée!  "), "creme_brulee")
        XCTAssertEqual(ScriptingTools.toolName(prefix: "Microsoft Outlook", command: "send"), "microsoft_outlook_send")
        let valid = try! NSRegularExpression(pattern: "^[a-z0-9_]{1,64}$")
        for dictionary in [textEdit, safari, finder] {
            let tools = ScriptingTools.tools(for: dictionary, prefix: "some app")
            XCTAssertEqual(Set(tools.map(\.name)).count, tools.count, "tool names are unique")
            for tool in tools {
                XCTAssertNotNil(valid.firstMatch(in: tool.name, range: NSRange(tool.name.startIndex..., in: tool.name)), tool.name)
            }
        }
    }

    func testTextEditMakeSchema() throws {
        let tools = ScriptingTools.tools(for: textEdit, prefix: "TextEdit")
        let make = try tool("textedit_make", in: tools)
        XCTAssertEqual(make.eventCode, "corecrel")
        XCTAssertEqual(make.suite, "Standard Suite")
        XCTAssertFalse(make.readOnly)
        XCTAssertTrue(make.description.contains("Make a new object."))
        let schema = make.inputSchema
        XCTAssertEqual(schema["type"], "object")
        XCTAssertEqual(schema["required"], ["new"])
        XCTAssertEqual(schema["additionalProperties"], false)
        XCTAssertEqual(Set(schema["properties"]?.objectValue?.keys.map { $0 } ?? []), ["new", "at", "with_data", "with_properties"])
        XCTAssertTrue(schema["properties"]?["new"]?["enum"]?.arrayValue?.contains("document") ?? false)
        XCTAssertEqual(schema["properties"]?["with_properties"]?["type"], "object")
        XCTAssertNotNil(schema["properties"]?["at"]?["anyOf"], "a location specifier is an insertion or an object")
    }

    func testCloseSchemaAndRisks() throws {
        let tools = ScriptingTools.tools(for: textEdit, prefix: "TextEdit")
        let close = try tool("textedit_close", in: tools)
        XCTAssertEqual(close.inputSchema["required"], ["direct"])
        XCTAssertEqual(close.inputSchema["properties"]?["direct"]?["required"], ["path"])
        XCTAssertEqual(close.inputSchema["properties"]?["saving"]?["enum"], ["ask", "no", "yes"])
        XCTAssertEqual(close.risks, [.close])
        XCTAssertEqual(try tool("textedit_delete", in: tools).risks, [.delete])
        XCTAssertEqual(try tool("textedit_quit", in: tools).risks, [.close])
        XCTAssertEqual(try tool("textedit_make", in: tools).risks, [])
        for name in ["textedit_get", "textedit_count", "textedit_exists"] {
            let readOnly = try tool(name, in: tools)
            XCTAssertTrue(readOnly.readOnly, name)
            XCTAssertEqual(readOnly.mcpDefinition["annotations"]?["readOnlyHint"], true)
        }
        XCTAssertEqual(close.mcpDefinition["annotations"]?["destructiveHint"], true)
    }

    func testSafariDoJavaScriptSchema() throws {
        let tools = ScriptingTools.tools(for: safari, prefix: "Safari")
        let javaScript = try tool("safari_do_javascript", in: tools)
        XCTAssertEqual(javaScript.inputSchema["required"], ["direct"])
        XCTAssertEqual(javaScript.inputSchema["properties"]?["direct"]?["type"], "string")
        // "document or tab" collapse into one specifier schema.
        let target = try XCTUnwrap(javaScript.inputSchema["properties"]?["in"])
        XCTAssertNil(target["anyOf"])
        XCTAssertEqual(target["required"], ["path"])
        XCTAssertTrue(target["description"]?.stringValue?.contains("A document or tab") ?? false)
        XCTAssertNotNil(try tool("safari_search_the_web", in: tools).inputSchema["properties"]?["for"])
    }

    func testHiddenCommandsAreLeftOut() throws {
        let hidden = safari.commands.filter(\.hidden).map(\.name)
        XCTAssertFalse(hidden.isEmpty)
        let names = Set(ScriptingTools.tools(for: safari, prefix: nil).map(\.command))
        XCTAssertTrue(names.isDisjoint(with: hidden))
        XCTAssertTrue(Set(ScriptingTools.tools(for: safari, prefix: nil, includeHidden: true).map(\.command)).isSuperset(of: hidden))
    }

    func testFinderToolsCoverItsCommands() {
        let tools = ScriptingTools.tools(for: finder, prefix: "Finder")
        XCTAssertEqual(tools.count, finder.commands.filter { !$0.hidden }.count)
        XCTAssertTrue(tools.contains { $0.name == "finder_empty" })
        let encoded = try? JSONValue.encode(tools)
        XCTAssertNotNil(encoded?[0]?["input_schema"])
    }
}
