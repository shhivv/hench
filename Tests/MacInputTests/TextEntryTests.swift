import AppKit
import HostKit
import MacSystem
import XCTest
@testable import MacInput

/// A channel that types, or fails the way a channel without its private API does.
final class TypingChannel: InputDelivering, @unchecked Sendable {
    let name: String
    var error: HostError?
    var typed: [String] = []

    init(_ name: String, error: HostError? = nil) { self.name = name; self.error = error }

    func type(_ target: InputTarget, text: String) throws -> ChannelUse {
        if let error { throw error }
        typed.append(text)
        return ChannelUse(.processInput, "\(name).type")
    }

    func press(_ target: InputTarget, chord: KeyChord) throws -> ChannelUse {
        if let error { throw error }
        return ChannelUse(.processInput, "\(name).key")
    }

    func click(_ target: InputTarget, at point: Point, button: MouseButton, count: Int, modifiers: KeyModifiers) throws -> ChannelUse { fatalError() }
    func drag(_ target: InputTarget, along path: [Point], modifiers: KeyModifiers) throws -> ChannelUse { fatalError() }
    func scroll(_ target: InputTarget, at point: Point, dx: Double, dy: Double) throws -> ChannelUse { fatalError() }
}

final class TextEntryTests: XCTestCase {
    let target = InputTarget(pid: 42)
    let unavailable = HostError(.privateAPIUnavailable, "no SkyLight")

    func testTypesInTheBackgroundFirst() throws {
        let background = TypingChannel("skylight")
        let foreground = TypingChannel("hid")
        let use = try TextEntry(background: background, foreground: foreground).enter(target, text: "hi")
        XCTAssertEqual(use.mechanism, "skylight.type")
        XCTAssertEqual(foreground.typed, [])
    }

    func testFallsThroughOnlyWhenAMethodCannotStart() throws {
        let foreground = TypingChannel("hid")
        let entry = TextEntry(background: TypingChannel("skylight", error: unavailable), foreground: foreground)
        XCTAssertEqual(try entry.enter(target, text: "hi").mechanism, "hid.type")
        XCTAssertEqual(foreground.typed, ["hi"])

        let busy = TextEntry(background: TypingChannel("skylight", error: HostError(.targetUnavailable, "quit")), foreground: foreground)
        XCTAssertThrowsError(try busy.enter(target, text: "again")) { error in
            XCTAssertEqual((error as? HostError)?.code, .targetUnavailable)
        }
        XCTAssertEqual(foreground.typed, ["hi"], "text that may be half typed is never entered a second time")
    }

    func testPasteComesBeforeTheForeground() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.thirdhand.test.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("thirdhand-macinput-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paste = Paste(input: TypingChannel("menu"), ledger: nil, pasteboard: pasteboard, options: .init(blindDelayMs: 0),
                          archiveDirectory: directory, watch: { _ in nil })
        let entry = TextEntry(background: TypingChannel("skylight", error: unavailable), paste: paste, foreground: TypingChannel("hid"))
        XCTAssertEqual(try entry.enter(target, text: "hi").mechanism, "paste+menu.key")
        XCTAssertEqual(try entry.enter(target, text: "hi", methods: [.foreground]).mechanism, "hid.type")
    }

    func testNothingAvailableIsAnError() {
        let entry = TextEntry(background: TypingChannel("skylight", error: unavailable))
        XCTAssertThrowsError(try entry.enter(target, text: "hi")) { error in
            XCTAssertEqual((error as? HostError)?.code, .privateAPIUnavailable)
        }
    }
}

final class CapabilityTests: XCTestCase {
    func testReportsSymbolsAndTheOSVersion() {
        let capabilities = InputCapabilities.current()
        XCTAssertEqual(capabilities.macOS, MacOS.versionString)
        XCTAssertEqual(capabilities.processInput, SkyLight.isAvailable && CGPreflightPostEventAccess())
        XCTAssertEqual(capabilities.json["missing"], .array(capabilities.missing.map(JSONValue.string)))
    }

    func testPrivateAPIsOffMeansNoProcessInput() {
        PrivateAPI.enabled = false
        defer { PrivateAPI.enabled = true }
        let capabilities = InputCapabilities.current()
        XCTAssertFalse(capabilities.processInput)
        XCTAssertFalse(capabilities.chromiumKeys)
        XCTAssertEqual(Set(capabilities.missing), Set(SkyLight.all))
        XCTAssertThrowsError(try SkyLight.ensureAvailable()) { error in
            XCTAssertEqual((error as? HostError)?.code, .privateAPIUnavailable)
        }
    }
}
