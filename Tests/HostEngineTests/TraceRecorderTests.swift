import Foundation
import HostKit
import XCTest
@testable import HostEngine

final class TraceRecorderTests: XCTestCase {
    var dir: TemporaryDirectory!

    override func setUp() { dir = TemporaryDirectory("traces") }
    override func tearDown() { dir.remove() }

    private func snapshot(_ elements: [Element], revision: String = "r1") -> Snapshot {
        Snapshot(pid: 10, windowID: 3, application: "Mail", bundleID: "com.apple.mail", window: "Inbox", revision: revision, elements: elements)
    }

    private func step(_ index: Int, text: String = "hello") -> TraceStep {
        let before = snapshot([Element(id: "ax_1", role: "AXTextField", name: "To", focused: true),
                               Element(id: "ax_2", role: "AXButton", name: "Send")])
        let after = snapshot([Element(id: "ax_1", role: "AXTextField", name: "To", value: .string(text), focused: true),
                              Element(id: "ax_3", role: "AXStaticText", name: "Sent")], revision: "r2")
        return TraceStep(taskID: "task/1", index: index, subStep: "Fill in the recipient", snapshot: SnapshotSummary(before),
                         candidates: [before.elements[0].compact], action: ["op": "act", "args": ["text": .string(text)]],
                         channel: ChannelUse(.accessibility, "ax.set_value"), diff: DiffSummary(before: before, after: after), outcome: "done")
    }

    func testNothingIsWrittenWhenTracesAreOff() {
        let recorder = TraceRecorder(root: dir.path("traces"), enabled: false)
        recorder.record(step(0))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path("traces").path))
        XCTAssertTrue(recorder.steps(for: "task/1").isEmpty)
    }

    func testStepsAreRedactedJSONLinesPerTask() throws {
        let recorder = TraceRecorder(root: dir.path("traces"), enabled: true)
        recorder.record(step(0, text: "hunter2"), secrets: ["hunter2"])
        recorder.record(step(1, text: "plain"), secrets: ["hunter2"])

        let url = recorder.url(for: "task/1")
        XCTAssertEqual(url.lastPathComponent, "task_1.jsonl", "task ids cannot escape the folder")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("hunter2"))
        XCTAssertEqual(text.split(separator: "\n").count, 2)

        let steps = recorder.steps(for: "task/1")
        XCTAssertEqual(steps.map(\.index), [0, 1])
        XCTAssertEqual(steps[0].action["args"]?["text"], "[secret]")
        XCTAssertEqual(steps[1].action["args"]?["text"], "plain")
        XCTAssertEqual(steps[0].snapshot?.elementCount, 2)
        XCTAssertEqual(steps[0].snapshot?.focused?.id, "ax_1")
        XCTAssertEqual(steps[0].diff, DiffSummary(added: 1, removed: 1, changed: 1, revisionChanged: true))
        XCTAssertEqual(steps[0].channel?.mechanism, "ax.set_value")

        let line = try JSONValue.parse(String(text.split(separator: "\n")[0]))
        XCTAssertNotNil(line["sub_step"])
        XCTAssertNotNil(line["snapshot"]?["element_count"])
    }

    func testTheTraceFolderIsExcludedFromBackups() throws {
        let root = dir.path("traces")
        TraceRecorder(root: root, enabled: true).record(step(0))
        let values = try root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }
}
