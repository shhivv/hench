import HostKit
import MacSystem
import XCTest
@testable import MacAX

/// TextEdit, an instance of its own on a temporary document, never brought to the front: text set through
/// accessibility, menu commands run in the background, windows that come and go.
final class TextEditLiveTests: XCTestCase {
    private var folder: URL?
    private var textEdit: LiveApp?

    override func setUpWithError() throws {
        try Live.require()
        let folder = try Live.temporaryDirectory("textedit")
        self.folder = folder
        let file = folder.appendingPathComponent("note.txt")
        try "original text\n".write(to: file, atomically: true, encoding: .utf8)
        textEdit = try LiveApp.launch("TextEdit", document: file)
    }

    override func tearDown() {
        textEdit?.quit()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func testSetsTextReadsItBackAndReportsTheOldSnapshotStale() throws {
        let app = try AXApp(pid: try XCTUnwrap(textEdit).pid)
        defer { app.release() }
        let input = RecordingInput()
        let snapshot = try app.observe()
        let area = try XCTUnwrap(snapshot.elements.first { $0.role == "TextArea" }, "\(snapshot.elements.map(\.compact))")
        XCTAssertEqual(area.value?.stringValue, "original text\n")
        XCTAssertTrue(area.actions.contains(.setValue))

        let use = try app.perform(.setValue, element: area.id, in: snapshot, value: "Hello from MacAX", input: input)
        XCTAssertEqual(use, ChannelUse(.accessibility, "ax.selected_text"))
        XCTAssertEqual(input.calls, [], "the text went in through accessibility")
        let edited = try app.observe()
        XCTAssertEqual(edited.element(area.id)?.value?.stringValue, "Hello from MacAX", "same id, new value")
        guard case .stale(let reason) = try app.freshness(of: snapshot, element: area.id) else {
            return XCTFail("the old snapshot's text area no longer holds what it showed")
        }
        XCTAssertTrue(reason.contains("value"), reason)
        XCTAssertTrue(try app.freshness(of: edited, element: area.id).isFresh)
    }

    /// A command whose target is the app (File > New) runs in the background; a new window is a structural
    /// change, but not one the old window shows, so its snapshot stays fresh (arc-cua's rule).
    func testRunsAMenuCommandInTheBackgroundAndClosesTheWindowItOpened() throws {
        let app = try AXApp(pid: try XCTUnwrap(textEdit).pid)
        defer { app.release() }
        let input = RecordingInput()
        let snapshot = try app.observe()
        let before = Set(try app.windows().map(\.windowID))
        let marker = app.changeMarker
        let started = HostClock.nowMs()
        XCTAssertEqual(try app.runCommand(path: ["File", "New"]), ChannelUse(.accessibility, "menu"))
        let changes = try app.waitForStructureChange(since: marker, timeout: 3)
        Live.report("File > New: structure changed after \(Int(HostClock.nowMs() - started)) ms: \(changes)")
        XCTAssertTrue(changes.contains { $0.hasPrefix("AXWindowCreated") }, "\(changes)")
        // The document's window is no longer main: TextEdit adds a group to it then, so arc-cua's rule may call it
        // changed; its own elements keep their ids either way.
        switch try app.freshness(of: snapshot) {
        case .fresh: Live.report("File > New: the document's snapshot is fresh")
        case .changed(_, let now):
            let new = Set(now.elements.map(\.id)).subtracting(snapshot.elements.map(\.id))
            Live.report("File > New: the document's snapshot changed, new \(now.elements.filter { new.contains($0.id) }.map { $0.compact.jsonString() })")
            XCTAssertTrue(Set(snapshot.elements.map(\.id)).isSubset(of: now.elements.map(\.id)), "no element lost its id")
        case .stale(let reason): XCTFail(reason)
        }

        let opened = try XCTUnwrap(try app.windows().first { !before.contains($0.windowID) }, "a new window")
        let untitled = try app.observe(windowID: opened.windowID)
        XCTAssertTrue(untitled.elements.contains { $0.role == "TextArea" })
        let close = try XCTUnwrap(untitled.elements.first { $0.metadata["window_control"] == "close" })
        XCTAssertEqual(try app.perform(.click, element: close.id, in: untitled, input: input), ChannelUse(.accessibility, "ax.press"))
        XCTAssertTrue(Live.waitFor(3) { !AppWindows.exists(opened.windowID) }, "the new, empty window closed")
        XCTAssertEqual(input.calls, [])
        XCTAssertThrowsError(try app.freshness(of: untitled)) { error in
            XCTAssertEqual((error as? HostError)?.code, .targetUnavailable)
        }
    }

    /// The brief's flow: Save As… from the menu, the old snapshot changed by the sheet, the sheet cancelled. An
    /// app that has never been active validates its document commands as disabled and ignores them when pressed
    /// (through accessibility or a posted shortcut alike), so without bringing it forward there may be no sheet.
    func testSaveAsOpensASheetThatCancels() throws {
        let app = try AXApp(pid: try XCTUnwrap(textEdit).pid)
        defer { app.release() }
        let input = RecordingInput()
        let snapshot = try app.observe()
        let area = try XCTUnwrap(snapshot.elements.first { $0.role == "TextArea" })
        try app.perform(.setValue, element: area.id, in: snapshot, value: "Saved as something else", input: input)
        let edited = try app.observe()

        let commands = try app.commands(query: "File >")
        let saveAs = try XCTUnwrap(commands.first { $0.path == ["File", "Save As…"] }, "\(commands.map(\.pathText))")
        let marker = app.changeMarker
        let started = HostClock.nowMs()
        XCTAssertEqual(try app.runCommand(path: saveAs.path), ChannelUse(.accessibility, "menu"))
        let changes = try app.waitForStructureChange(since: marker, timeout: 3)
        Live.report("\(saveAs.pathText) (read enabled: \(saveAs.enabled)): \(changes.isEmpty ? "no change" : "changed") after \(Int(HostClock.nowMs() - started)) ms: \(changes)")
        try XCTSkipIf(changes.isEmpty && !saveAs.enabled,
                      "Save As… reads disabled and opened no sheet in a TextEdit that was never active; it needs bringing forward")

        guard case .changed(let summaries, let fresh) = try app.freshness(of: edited) else {
            return XCTFail("a sheet over the window makes the edited snapshot changed")
        }
        XCTAssertFalse(summaries.isEmpty)
        let modal = fresh.context["modal"]?.arrayValue ?? []
        XCTAssertTrue(modal.contains { $0["role"]?.stringValue == "Sheet" }, "context names the sheet: \(modal)")
        let cancel = try XCTUnwrap(fresh.elements.first { $0.role == "Button" && $0.name == "Cancel" },
                                   "\(fresh.elements.filter { $0.role == "Button" }.map(\.name))")
        let probe = app.settleProbe()
        XCTAssertEqual(try app.perform(.click, element: cancel.id, in: fresh, input: input), ChannelUse(.accessibility, "ax.press"))
        let report = app.settle(since: probe, timeout: 3)
        let after = try app.observe()
        Live.report("cancel settled \(report.compact.jsonString()); \(after.elements.count) elements")
        XCTAssertNil(after.context["modal"], "the sheet is gone")
        XCTAssertEqual(after.element(area.id)?.value?.stringValue, "Saved as something else")
        XCTAssertEqual(input.calls, [], "nothing needed input events")
    }

    func testTypingIntoTheDocumentFallsBackToInputOnlyWhenAccessibilityCannot() throws {
        let app = try AXApp(pid: try XCTUnwrap(textEdit).pid)
        defer { app.release() }
        let input = RecordingInput()
        let snapshot = try app.observe()
        let area = try XCTUnwrap(snapshot.elements.first { $0.role == "TextArea" })
        XCTAssertEqual(try app.perform(.typeText, element: area.id, in: snapshot, value: "typed", input: input),
                       ChannelUse(.accessibility, "ax.selected_text"))
        // A key press has no accessibility route; it goes to input.
        let again = try app.observe()
        XCTAssertEqual(try app.perform(.pressKey, in: again, key: KeyChord(key: "ENTER"), input: input), ChannelUse(.processInput, "stub.press"))
        XCTAssertEqual(input.calls, ["press ENTER"])
        // Without input there is no way to press a key.
        XCTAssertThrowsError(try app.perform(.pressKey, in: again, key: KeyChord(key: "ENTER"))) { error in
            XCTAssertEqual((error as? HostError)?.code, .unsupportedAction)
        }
        // MOD+A selects the focused text through accessibility, not a key event.
        XCTAssertEqual(try app.perform(.hotkey, in: again, key: KeyChord(key: "A", modifiers: .command), input: input).tier, .accessibility)
        XCTAssertEqual(input.calls, ["press ENTER"])
    }
}
