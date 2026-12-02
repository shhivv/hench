import Foundation
import HostKit
import XCTest
@testable import MacScripting

final class SdefParserTests: XCTestCase {
    /// A parser whose includes resolve to the embedded CocoaStandard fixture, so tests never read the disk.
    static let parser = SdefParser(includeLoader: { url in
        guard url.path == "/System/Library/ScriptingDefinitions/CocoaStandard.sdef" else { throw HostError.notFound(url.path) }
        return Data(SdefFixtures.cocoaStandard.utf8)
    })

    static func dictionary(_ text: String) throws -> ScriptingDictionary { try parser.parse(Data(text.utf8)) }

    func testTextEdit() throws {
        let dictionary = try Self.dictionary(SdefFixtures.textEdit)
        XCTAssertEqual(dictionary.suites.map(\.name), ["Standard Suite", "Text Suite", "TextEdit suite", "Type Definitions", "Type Names"])
        XCTAssertTrue(dictionary.warnings.isEmpty, "\(dictionary.warnings)")

        let make = try XCTUnwrap(dictionary.command(named: "make"))
        XCTAssertEqual(make.code, "corecrel")
        XCTAssertEqual(make.eventClass, "core")
        XCTAssertNil(make.directParameter)
        XCTAssertEqual(make.parameters.map(\.name), ["new", "at", "with data", "with properties"])
        XCTAssertEqual(make.parameters.map(\.optional), [false, true, true, true])
        XCTAssertEqual(make.parameters[0].code, "kocl")
        XCTAssertEqual(make.parameters[0].types, [.init("type")])
        XCTAssertEqual(make.result?.types, [.init("specifier")])

        let close = try XCTUnwrap(dictionary.command(named: "close"))
        XCTAssertEqual(close.directParameter?.types, [.init("specifier")])
        XCTAssertEqual(close.parameters.first?.types, [.init("savo")])

        // The TextEdit suite's class-extension adds "text" to the Standard Suite's document.
        let document = try XCTUnwrap(dictionary.classDefinition(named: "documents"))
        XCTAssertEqual(document.code, "docu")
        let text = try XCTUnwrap(dictionary.properties(of: document).first { $0.name == "text" })
        XCTAssertEqual(text.code, "ctxt")
        XCTAssertEqual(text.types, [.init("text.ctxt")])
        XCTAssertEqual(dictionary.classDefinition(named: "text.ctxt")?.code, "ctxt", "classes are found by their sdef id")
        // Inherited from item.
        XCTAssertEqual(dictionary.properties(of: document).first { $0.name == "class" }?.access, .readOnly)

        XCTAssertEqual(Set(dictionary.topLevelClasses), ["document", "window"])
        XCTAssertEqual(dictionary.enumeration(named: "savo")?.enumerators.map(\.name), ["ask", "no", "yes"])
        XCTAssertEqual(dictionary.enumeratorCode(named: "no", inEnumeration: "savo"), "no  ")
        XCTAssertEqual(dictionary.propertyCode(named: "text", inClass: "docu"), "ctxt")
        XCTAssertEqual(dictionary.className(for: "cpar"), "paragraph")
        XCTAssertEqual(dictionary.pluralClassName(for: "cpar"), "paragraphs")
        XCTAssertEqual(dictionary.classDefinition(named: "print settings")?.properties.count, 10)
    }

    func testFinder() throws {
        let dictionary = try Self.dictionary(SdefFixtures.finder)
        XCTAssertTrue(dictionary.warnings.isEmpty, "\(dictionary.warnings)")
        XCTAssertGreaterThan(dictionary.commands.count, 20)
        XCTAssertGreaterThan(dictionary.classes.count, 30)
        let application = try XCTUnwrap(dictionary.classDefinition(named: "application"))
        XCTAssertEqual(dictionary.properties(of: application).first { $0.name == "startup disk" }?.code, "sdsk")
        // disk → container → item: name comes from item.
        let disk = try XCTUnwrap(dictionary.classDefinition(named: "disk"))
        XCTAssertEqual(disk.inherits, "container")
        XCTAssertEqual(dictionary.properties(of: disk).first { $0.name == "name" }?.code, "pnam")
        XCTAssertTrue(dictionary.elements(of: disk).contains { $0.type == "file" })
        XCTAssertEqual(dictionary.propertyClass("sdsk", inClass: "capp"), "cdis")
        XCTAssertEqual(dictionary.command(named: "empty")?.code, "fndrempt")
    }

    func testSafariIncludesTheStandardSuite() throws {
        let dictionary = try Self.dictionary(SdefFixtures.safari)
        XCTAssertTrue(dictionary.warnings.isEmpty, "\(dictionary.warnings)")
        XCTAssertEqual(dictionary.suites.first?.name, "Standard Suite", "CocoaStandard's suites come in where the include stands")
        XCTAssertNotNil(dictionary.command(named: "close"))
        XCTAssertNotNil(dictionary.command(named: "make"))

        let javaScript = try XCTUnwrap(dictionary.command(named: "do JavaScript"))
        XCTAssertEqual(javaScript.code, "sfridojs")
        XCTAssertEqual(javaScript.directParameter?.types, [.init("text")])
        let target = try XCTUnwrap(javaScript.parameters.first)
        XCTAssertEqual(target.name, "in")
        XCTAssertEqual(target.code, "dcnm")
        XCTAssertEqual(target.types, [.init("document"), .init("tab")], "types given as <type> children")
        XCTAssertEqual(target.cocoaKey, "Target")

        // Safari's class-extension of the standard window adds tabs.
        let window = try XCTUnwrap(dictionary.classDefinition(named: "window"))
        XCTAssertEqual(window.code, "cwin")
        XCTAssertEqual(dictionary.properties(of: window).first { $0.name == "current tab" }?.code, "cTab")
        XCTAssertTrue(dictionary.elements(of: window).contains { $0.type == "tab" })
        XCTAssertEqual(window.cocoaClass, "NSWindow")
        let tab = try XCTUnwrap(dictionary.classDefinition(named: "tab"))
        XCTAssertEqual(tab.code, "bTab")
        XCTAssertEqual(tab.cocoaClass, "BrowserTabViewItem")
        XCTAssertEqual(dictionary.propertyCode(named: "URL", inClass: "bTab"), "pURL")
        XCTAssertEqual(dictionary.propertyClass("cTab", inClass: "cwin"), "bTab")
        XCTAssertTrue(tab.respondsTo.contains("do JavaScript"))
    }

    func testSuiteContentsIncludeExcludesCommands() throws {
        let sdef = """
        <?xml version="1.0" encoding="UTF-8"?>
        <dictionary xmlns:xi="http://www.w3.org/2003/XInclude">
          <suite name="Standard Suite" code="????" description="Common classes and commands.">
            <xi:include href="file:///System/Library/ScriptingDefinitions/CocoaStandard.sdef" xpointer="xpointer(/dictionary/suite/node()[not(self::command and ((@name = 'delete') or (@name = 'save')))])"/>
            <command name="save" code="coresave" description="App's own save."><direct-parameter type="specifier"/></command>
          </suite>
        </dictionary>
        """
        let dictionary = try Self.dictionary(sdef)
        XCTAssertEqual(dictionary.suites.count, 1)
        let names = dictionary.suites[0].commands.map(\.name)
        XCTAssertFalse(names.contains("delete"))
        XCTAssertEqual(names.filter { $0 == "save" }.count, 1, "only the app's own save")
        XCTAssertTrue(names.contains("make"))
        XCTAssertNotNil(dictionary.classDefinition(named: "window"), "classes come in with the suite's contents")
    }

    func testIncludesThatCannotBeFollowedBecomeWarnings() throws {
        let sdef = """
        <dictionary xmlns:xi="http://www.w3.org/2003/XInclude">
          <xi:include href="https://example.com/evil.sdef" xpointer="xpointer(/dictionary/suite)"/>
          <xi:include href="file:///System/Library/ScriptingDefinitions/Missing.sdef" xpointer="xpointer(/dictionary/suite)"/>
          <xi:include href="file:///System/Library/ScriptingDefinitions/CocoaStandard.sdef" xpointer="xpointer(//command)"/>
          <suite name="Own" code="own "><command name="ping" code="ownepong"/><command name="bad" code="short"/></suite>
        </dictionary>
        """
        let dictionary = try Self.dictionary(sdef)
        XCTAssertEqual(dictionary.suites.map(\.name), ["Own"])
        XCTAssertEqual(dictionary.commands.map(\.name), ["ping"])
        XCTAssertEqual(dictionary.warnings.count, 4, "\(dictionary.warnings)")
    }

    func testXPointerForms() {
        XCTAssertEqual(SdefParser.xpointer(nil), .suites(name: nil))
        XCTAssertEqual(SdefParser.xpointer("xpointer(/dictionary/suite)"), .suites(name: nil))
        XCTAssertEqual(SdefParser.xpointer("xpointer(/dictionary/suite[@name='Text Suite'])"), .suites(name: "Text Suite"))
        XCTAssertEqual(SdefParser.xpointer("xpointer(/dictionary/suite/node()[not(self::command and @name = 'make')])"),
                       .suiteContents(excludingCommands: ["make"]))
        if case .unsupported = SdefParser.xpointer("xpointer(//class)") {} else { XCTFail("expected unsupported") }
    }

    func testInvalidXMLFails() {
        XCTAssertThrowsError(try Self.dictionary("<dictionary><suite></dictionary>")) { error in
            XCTAssertEqual((error as? HostError)?.code, .scriptError)
        }
        XCTAssertThrowsError(try Self.dictionary("<plist/>"))
    }

    func testExternalEntitiesAreNotLoaded() throws {
        let sdef = """
        <?xml version="1.0"?>
        <!DOCTYPE dictionary [<!ENTITY leak SYSTEM "file:///etc/hosts">]>
        <dictionary><suite name="&leak;" code="leak"/></dictionary>
        """
        let dictionary = try? Self.dictionary(sdef)
        XCTAssertFalse(dictionary?.suites.first?.name.contains("localhost") ?? false)
    }

    func testCodableRoundTripKeepsLookups() throws {
        let dictionary = try Self.dictionary(SdefFixtures.textEdit)
        let decoded = try JSONDecoder().decode(ScriptingDictionary.self, from: JSONEncoder().encode(dictionary))
        XCTAssertEqual(decoded, dictionary)
        XCTAssertEqual(decoded.command(named: "make")?.code, "corecrel")
    }

    func testLoaderReadsInstalledApps() throws {
        // Reads bundles only; nothing is launched.
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: textEdit.path), "TextEdit is not installed")
        let dictionary = try DictionaryLoader.load(appURL: textEdit)
        XCTAssertNotNil(dictionary.command(named: "make"))
        XCTAssertThrowsError(try DictionaryLoader.load(appURL: URL(fileURLWithPath: "/System/Applications/Calculator.app"))) { error in
            XCTAssertEqual((error as? HostError)?.code, .notFound)
        }
    }
}
