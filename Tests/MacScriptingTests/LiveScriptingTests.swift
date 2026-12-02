import AppKit
import Carbon
import Foundation
import HostKit
import MacSystem
import XCTest
@testable import MacScripting

/// Live: Finder read-only, and a TextEdit instance of the test's own, addressed by pid.
final class LiveScriptingTests: XCTestCase {
    let runner = AppleEventRunner()

    func finderPID() throws -> pid_t {
        try Live.requireEnabled()
        let pid = try XCTUnwrap(RunningApps.running(bundleID: "com.apple.finder").first?.processIdentifier, "Finder is not running")
        try Live.requireConsent(pid, "Finder")
        return pid
    }

    func startupDiskName() throws -> String {
        try XCTUnwrap(URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName)
    }

    func testFinderStartupDiskThroughEveryPath() async throws {
        let pid = try finderPID()
        let expected = try startupDiskName()

        let appleScript = try await runner.run("tell application id \"com.apple.finder\" to get name of startup disk", target: .pid(pid))
        XCTAssertEqual(appleScript.value, .string(expected))

        let jxa = try await runner.run("Application('Finder').startupDisk.name()", language: .javaScript, target: .pid(pid))
        XCTAssertEqual(jxa.value, .string(expected))

        let finder = try DictionaryLoader.load(appURL: try XCTUnwrap(RunningApps.app(pid)?.bundleURL))
        let get = try XCTUnwrap(ScriptingTools.tools(for: finder, prefix: "Finder").first { $0.name == "finder_get" })
        let tool = try await runner.call(get, arguments: ["direct": ["path": [["property": "startup disk"], ["property": "name"]]]],
                                         dictionary: finder, target: .pid(pid))
        XCTAssertEqual(tool.value, .string(expected))
        XCTAssertEqual(tool.channel.mechanism, "apple_event")

        // A specifier result comes back as text plus a path that can be sent again.
        let disk = try await runner.send(.get(.property("sdsk", of: .application)), to: .pid(pid), naming: finder)
        XCTAssertEqual(disk.value["specifier"]?.stringValue?.hasPrefix("startup disk"), true, "\(disk.value)")
        let again = try await runner.call(get, arguments: ["direct": ["path": .array((disk.value["path"]?.arrayValue ?? []) + [["property": "name"]])]],
                                          dictionary: finder, target: .pid(pid))
        XCTAssertEqual(again.value, .string(expected))
        Report.note("Finder startup disk via AppleScript, JXA, generated tool and specifier round trip: \(expected); tool \(tool.elapsedMs) ms")
    }

    /// Without a target, the send proc still checks each app the script names, silently.
    func testUntargetedScriptsReachRunningAppsWithConsent() async throws {
        _ = try finderPID()
        let expected = try startupDiskName()
        let byName = try await runner.run("tell application \"Finder\" to get name of startup disk")
        XCTAssertEqual(byName.value, .string(expected))
        let byID = try await runner.run("tell application id \"com.apple.finder\" to get name of startup disk")
        XCTAssertEqual(byID.value, .string(expected))
        let jxa = try await runner.run("Application('com.apple.finder').startupDisk.name()", language: .javaScript)
        XCTAssertEqual(jxa.value, .string(expected))
        Report.note("Untargeted AppleScript (by name and id) and JXA reached Finder through the consent check")
    }

    /// The send proc refuses an app whose consent is undecided. The event goes to a stub, never to the app.
    func testSendProcRefusesAppsThatWouldPrompt() throws {
        try Live.requireEnabled()
        let candidates = RunningApps.running(bundleID: Browser.safari.bundleID) + RunningApps.running(bundleID: "com.apple.mail")
        guard let app = candidates.first(where: { AutomationConsent.status(for: .pid($0.processIdentifier)) == .wouldPrompt }) else {
            throw XCTSkip("No running Safari or Mail with undecided consent to test against")
        }
        let session = ScriptSession(policy: ScriptPolicy(), timeout: 5, pinnedPID: nil, pinnedBundleID: nil)
        session.defaultSend = { _, _, _, _, _, _, _, _ in
            XCTFail("the event was handed on")
            return OSErr(noErr)
        }
        let event = NSAppleEventDescriptor.appleEvent(withEventClass: FourCC("core").rawValue, eventID: FourCC("getd").rawValue,
                                                      targetDescriptor: NSAppleEventDescriptor(processIdentifier: app.processIdentifier),
                                                      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        let result = session.send(event.aeDesc!, nil, AESendMode(kAEWaitReply), AESendPriority(kAENormalPriority), -1, nil, nil)
        XCTAssertEqual(result, OSErr(errAEEventWouldRequireUserConsent))
        XCTAssertEqual(session.refused?.code, .consentRequired)
        Report.note("Send proc refused \(app.localizedName ?? "?") (consent would prompt) without sending: \(session.refused?.message ?? "")")
    }

    func testFinderErrorsCarryTheOSAError() async throws {
        let pid = try finderPID()
        let missing = "thirdhand-no-such-disk-\(UUID().uuidString)"
        do {
            _ = try await runner.run("tell application id \"com.apple.finder\" to get name of disk \(AppleScriptLiteral.string(missing))", target: .pid(pid))
            XCTFail("expected an error")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .scriptError)
            XCTAssertEqual(error.details?["number"], -1728)
            XCTAssertNotNil(error.details?["range"])
            Report.note("Finder missing disk via AppleScript: \(error.code.rawValue) \(error.details?["number"]?.intValue ?? 0) \(error.message)")
        }
        do {
            let request = AppleEventRequest.get(.property("pnam", of: .element("cdis", .name(missing), of: .application)))
            _ = try await runner.send(request, to: .pid(pid))
            XCTFail("expected an error")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .scriptError)
            XCTAssertEqual(error.details?["number"], -1728)
            Report.note("Finder missing disk via Apple Event: \(error.code.rawValue) \(error.details?["number"]?.intValue ?? 0) \(error.message)")
        }
    }

    func testTextEditByPidThroughGeneratedTools() async throws {
        try Live.requireEnabled()
        let textEditURL = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: textEditURL.path), "TextEdit is not installed")
        let others = RunningApps.running(bundleID: "com.apple.TextEdit").map(\.processIdentifier)
        let pid = try Live.launchOwnInstance("TextEdit", bundleID: "com.apple.TextEdit")
        Report.note("TextEdit: own instance pid \(pid); other instances already running: \(others)")
        do {
            try Live.requireConsent(pid, "TextEdit")
            try await exerciseTextEdit(pid: pid, dictionary: try DictionaryLoader.load(appURL: textEditURL))
        } catch {
            await Live.quit(pid, runner: runner)
            throw error
        }
        await Live.quit(pid, runner: runner)
        XCTAssertFalse(ScriptSession.isAlive(pid), "our TextEdit quit")
        XCTAssertEqual(Set(RunningApps.running(bundleID: "com.apple.TextEdit").map(\.processIdentifier)), Set(others), "other instances untouched")
    }

    func exerciseTextEdit(pid: pid_t, dictionary: ScriptingDictionary) async throws {
        let tools = ScriptingTools.tools(for: dictionary, prefix: "TextEdit")
        func tool(_ name: String) throws -> ScriptingTool { try XCTUnwrap(tools.first { $0.name == name }) }
        let marker = "Third Hand live test \(UUID().uuidString) \"quoted\" & (do shell script \"x\")"

        let made = try await runner.call(try tool("textedit_make"), arguments: ["new": "document", "with_properties": ["text": .string(marker)]],
                                         dictionary: dictionary, target: .pid(pid))
        let document = try XCTUnwrap(made.value["path"]?.arrayValue, "make returns a specifier: \(made.value)")
        Report.note("TextEdit make returned \(made.value["specifier"]?.stringValue ?? "?") in \(made.elapsedMs) ms")

        let text = try await runner.call(try tool("textedit_get"), arguments: ["direct": ["path": .array(document + [["property": "text"]])]],
                                         dictionary: dictionary, target: .pid(pid))
        XCTAssertEqual(text.value, .string(marker))

        // A script naming TextEdit by bundle id still reaches only our instance, the run being pinned to its pid.
        // The comparison happens in the script so only a boolean comes back, whichever instance answered.
        let pinned = try await runner.run(
            "tell application id \"com.apple.TextEdit\" to return (text of document 1) is \(AppleScriptLiteral.string(marker))",
            target: .pid(pid))
        XCTAssertEqual(pinned.value, true, "the script's events went to the pinned process")

        _ = try await runner.call(try tool("textedit_close"), arguments: ["direct": ["path": .array(document)], "saving": "no"],
                                  dictionary: dictionary, target: .pid(pid))
        let count = try await runner.call(try tool("textedit_count"), arguments: ["direct": ["path": [["class": "document", "every": true]]]],
                                          dictionary: dictionary, target: .pid(pid))
        XCTAssertEqual(count.value, 0)
        Report.note("TextEdit by pid: make, get, pinned AppleScript, close (no save), count = \(count.value.jsonString())")
    }
}
