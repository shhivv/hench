import AppKit
import HostKit
import XCTest
@testable import MacInput

/// Stands in for the target app: on MOD+V it reads the pasteboard, as an app's paste does.
final class PastingApp: InputDelivering, @unchecked Sendable {
    let pasteboard: NSPasteboard
    var pasted: [String] = []
    var duringPaste: (() -> Void)?
    var fails = false

    init(_ pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

    func press(_ target: InputTarget, chord: KeyChord) throws -> ChannelUse {
        XCTAssertEqual(chord.description, "MOD+V")
        if fails { throw HostError(.targetUnavailable, "gone") }
        pasted.append(pasteboard.string(forType: .string) ?? "")
        duringPaste?()
        return ChannelUse(.accessibility, "ax.menu_shortcut")
    }

    func click(_ target: InputTarget, at point: Point, button: MouseButton, count: Int, modifiers: KeyModifiers) throws -> ChannelUse { fatalError() }
    func drag(_ target: InputTarget, along path: [Point], modifiers: KeyModifiers) throws -> ChannelUse { fatalError() }
    func scroll(_ target: InputTarget, at point: Point, dx: Double, dy: Double) throws -> ChannelUse { fatalError() }
    func type(_ target: InputTarget, text: String) throws -> ChannelUse { fatalError() }
}

final class PasteTests: XCTestCase {
    var pasteboard: NSPasteboard!
    var directory: URL!
    let ledger = RecordingLedger()
    let rich = NSPasteboard.PasteboardType("com.thirdhand.test.rich")

    override func setUpWithError() throws {
        pasteboard = NSPasteboard(name: NSPasteboard.Name("com.thirdhand.test.\(UUID().uuidString)"))
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("thirdhand-macinput-\(UUID().uuidString)")
        let first = NSPasteboardItem()
        first.setString("the user's text", forType: .string)
        first.setData(Data([1, 2, 3]), forType: rich)
        let second = NSPasteboardItem()
        second.setString("a second item", forType: .string)
        pasteboard.clearContents()
        pasteboard.writeObjects([first, second])
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: directory)
    }

    func makePaste(_ app: PastingApp) -> Paste {
        Paste(input: app, ledger: ledger, pasteboard: pasteboard, options: .init(blindDelayMs: 0), archiveDirectory: directory, watch: { _ in nil })
    }

    func contents() -> [[String: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type.rawValue, $0) } })
        }
    }

    func testPastesThenPutsEveryItemAndTypeBack() throws {
        let before = contents()
        let app = PastingApp(pasteboard)
        let use = try makePaste(app).enter(InputTarget(pid: 42), text: "Pasted by the host")
        XCTAssertEqual(use, ChannelUse(.accessibility, "paste+ax.menu_shortcut"))
        XCTAssertEqual(app.pasted, ["Pasted by the host"])
        XCTAssertEqual(contents(), before)
        XCTAssertEqual(contents().count, 2)

        let entry = try XCTUnwrap(ledger.entries.first)
        XCTAssertEqual(entry.kind, .clipboardChanged)
        guard case .restoreClipboard(let archive) = entry.undo else { return XCTFail("no clipboard undo") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive), "a restored clipboard's archive is gone, so the undo does nothing")
        XCTAssertNoThrow(try ClipboardArchive.restoreArchive(at: archive, to: pasteboard))
        XCTAssertEqual(contents(), before)
    }

    func testTheTextIsMarkedForClipboardManagersToSkip() throws {
        let app = PastingApp(pasteboard)
        var types: [String] = []
        app.duringPaste = { types = self.pasteboard.pasteboardItems?.first?.types.map(\.rawValue) ?? [] }
        _ = try makePaste(app).enter(InputTarget(pid: 42), text: "secret")
        XCTAssertTrue(Set(Paste.privateTypes).isSubset(of: types))
    }

    func testACopyMadeDuringThePasteIsLeftAlone() throws {
        let app = PastingApp(pasteboard)
        app.duringPaste = {
            self.pasteboard.clearContents()
            self.pasteboard.setString("copied meanwhile", forType: .string)
        }
        _ = try makePaste(app).enter(InputTarget(pid: 42), text: "x")
        XCTAssertEqual(pasteboard.string(forType: .string), "copied meanwhile")
    }

    func testTheClipboardComesBackWhenThePasteFails() {
        let before = contents()
        let app = PastingApp(pasteboard)
        app.fails = true
        XCTAssertThrowsError(try makePaste(app).enter(InputTarget(pid: 42), text: "x"))
        XCTAssertEqual(contents(), before)
    }

    func testAnArchiveSurvivesAFileRoundTripAndRestoresLater() throws {
        let before = contents()
        let archive = ClipboardArchive.capture(pasteboard)
        XCTAssertEqual(archive.items.map { $0.map(\.type) }.first?.contains(rich.rawValue), true)
        let url = try archive.save(in: directory)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
        XCTAssertEqual(try ClipboardArchive.load(url.path), archive)
        pasteboard.clearContents()
        try ClipboardArchive.restoreArchive(at: url.path, to: pasteboard)
        XCTAssertEqual(contents(), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testAnEmptyClipboardIsPutBackEmpty() throws {
        pasteboard.clearContents()
        _ = try makePaste(PastingApp(pasteboard)).enter(InputTarget(pid: 42), text: "x")
        XCTAssertEqual(pasteboard.pasteboardItems?.count ?? 0, 0)
    }
}
