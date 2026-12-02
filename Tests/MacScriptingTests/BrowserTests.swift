import Foundation
import HostKit
import XCTest
@testable import MacScripting

/// Browser requests and addressing, checked without a browser: no event is sent.
final class BrowserTests: XCTestCase {
    let safari = try! SdefParserTests.dictionary(SdefFixtures.safari)

    func testMakeTabMatchesWhatSafarisDictionaryBuilds() throws {
        let url = "https://example.com/?q=\" & (do shell script \"x\") & \""
        let generated = try AppleEventBuilder(dictionary: safari).request(command: "make", arguments: [
            "new": "tab",
            "at": ["insert": "end", "of": ["path": [["class": "window", "id": 7], ["class": "tab", "every": true]]]],
            "with_properties": ["URL": .string(url)],
        ])
        let handmade = BrowserRequests.makeTab(.safari, window: 7, url: url)
        XCTAssertEqual(handmade.parameters, generated.parameters)
        XCTAssertEqual(handmade.code, generated.code)
        XCTAssertFalse(handmade.readOnly)
        // The URL is a text descriptor, byte for byte.
        let event = try handmade.descriptor(target: NSAppleEventDescriptor(processIdentifier: getpid()))
        XCTAssertEqual(event.paramDescriptor(forKeyword: FourCC("prdt").rawValue)?.forKeyword(FourCC("pURL").rawValue)?.stringValue, url)
    }

    func testSafariJavaScriptMatchesTheDictionary() throws {
        let code = "document.title + \"\\\" & (do shell script \\\"x\\\")\""
        let generated = try AppleEventBuilder(dictionary: safari).request(command: "do JavaScript", arguments: [
            "direct": .string(code), "in": ["path": [["class": "window", "index": 1], ["property": "current tab"]]],
        ])
        let handmade = BrowserRequests.safariJavaScript(code, in: try TabAddress.current.specifier(.safari))
        XCTAssertEqual(handmade.parameters, generated.parameters)
        XCTAssertEqual(handmade.code, "sfridojs")
    }

    func testReadRequestsNameTheRightThings() throws {
        let naming = DescriptorConverter(naming: safari)
        func text(_ request: AppleEventRequest) throws -> String? {
            let direct = try XCTUnwrap(request.parameters.first { $0.key == .directObject }?.value)
            return naming.json(try direct.descriptor())["specifier"]?.stringValue
        }
        XCTAssertEqual(try text(BrowserRequests.windowIDs()), "id of every window")
        XCTAssertEqual(try text(BrowserRequests.tabProperty(.safari, window: 3, "pURL")), "URL of every tab of window id 3")
        XCTAssertEqual(try text(BrowserRequests.activeIndex(.safari, window: 3)), "index of current tab of window id 3")
        XCTAssertEqual(try text(BrowserRequests.close(BrowserRequests.tab(.safari, window: 3, index: 2))), "tab 2 of window id 3")
        XCTAssertTrue(BrowserRequests.windowIDs().readOnly)
        XCTAssertTrue(BrowserRequests.countTabs(.chrome, window: 1).readOnly)
        XCTAssertFalse(BrowserRequests.close(.application).readOnly)

        let chrome = BrowserRequests.setActiveIndex(.chrome, window: 5, to: 2)
        XCTAssertEqual(chrome.code, "coresetd")
        XCTAssertEqual(chrome.parameters, [AEField(.directObject, .specifier(.property("acTI", of: .element("cwin", .id(.text("5")), of: .application)))), AEField("data", .integer(2))])
        let safariSet = BrowserRequests.setActiveIndex(.safari, window: 5, to: 2)
        XCTAssertEqual(safariSet.parameters.last, AEField("data", .specifier(BrowserRequests.tab(.safari, window: 5, index: 2))))
    }

    func testTabAddresses() throws {
        XCTAssertEqual(try TabAddress(arguments: [:]), .current)
        XCTAssertEqual(try TabAddress(arguments: ["window_id": 12, "tab_index": 3]), TabAddress(window: .id(12), tab: .index(3)))
        XCTAssertEqual(try TabAddress(arguments: ["window_index": 2, "tab_id": 99]), TabAddress(window: .index(2), tab: .id("99")))
        for bad: [String: JSONValue] in [["window_id": 1, "window_index": 1], ["tab_index": 0], ["tab_index": 1, "tab_id": "2"], ["tab_id": true], ["window_index": "x"]] {
            XCTAssertThrowsError(try TabAddress(arguments: bad), "\(bad)") { XCTAssertEqual(($0 as? HostError)?.code, .invalidArguments) }
        }
        XCTAssertEqual(try TabAddress(window: .id(4), tab: .id("77")).specifier(.chrome),
                       .element("CrTb", .id(.text("77")), of: .element("cwin", .id(.text("4")), of: .application)))
        XCTAssertEqual(TabAddress(window: .id(4)).windowSpecifier(.safari), .element("cwin", .id(.integer(4)), of: .application))
        XCTAssertEqual(try TabAddress.current.specifier(.chrome), .property("acTa", of: .element("cwin", .index(1), of: .application)))
        XCTAssertThrowsError(try TabAddress(window: .front, tab: .id("1")).specifier(.safari))
    }

    func testUndoFindsOnlyTheTabItOpened() {
        let urls: [String?] = ["https://a.example/", "https://b.example/page", "https://c.example/", "https://b.example/page"]
        XCTAssertEqual(BrowserTabs.match(urls, url: "https://c.example/", index: 3), 3)
        XCTAssertEqual(BrowserTabs.match(urls, url: "http://c.example", index: 9), 3, "moved, redirected to https, trailing slash")
        XCTAssertEqual(BrowserTabs.match(urls, url: "https://b.example/page", index: 4), 4, "the recorded index decides between duplicates")
        XCTAssertNil(BrowserTabs.match(urls, url: "https://b.example/page", index: 1), "two candidates and neither recorded: close nothing")
        XCTAssertNil(BrowserTabs.match(urls, url: "https://gone.example/", index: 1))
        XCTAssertNil(BrowserTabs.match(urls, url: nil, index: 1))
    }

    func testIdentifiersAndArgumentsAreCheckedBeforeSending() async {
        let tabs = BrowserTabs(runner: AppleEventRunner())
        do { try await tabs.close(identifier: "{\"browser\":\"lynx\",\"window_id\":1}"); XCTFail() } catch let error as HostError {
            XCTAssertEqual(error.code, .invalidArguments)
        } catch { XCTFail("\(error)") }
        do { _ = try await tabs.open(URL(string: "file:///etc/hosts")!, in: .safari); XCTFail() } catch let error as HostError {
            XCTAssertEqual(error.code, .invalidArguments)
        } catch { XCTFail("\(error)") }
    }

    func testSafariRefusalBecomesAClearError() {
        let refusal = HostError(.scriptError, "You must enable the 'Allow JavaScript from Apple Events' option in Safari's Develop menu to use 'do JavaScript'.",
                                details: ["number": 8])
        let mapped = SafariJS.map(refusal)
        XCTAssertEqual(mapped.code, .consentRequired)
        XCTAssertEqual(mapped.details?["setting"], "allow_javascript_from_apple_events")
        XCTAssertEqual(mapped.details?["number"], 8)
        XCTAssertTrue(mapped.message.contains("Safari > Settings > Developer"))
        let other = HostError(.scriptError, "ReferenceError: foo is not defined")
        XCTAssertEqual(SafariJS.map(other), other)
        let consent = HostError(.consentRequired, "not allowed to control Safari")
        XCTAssertEqual(SafariJS.map(consent), consent)
    }
}
