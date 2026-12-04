import XCTest
@testable import HenchLink

/// Work Hench was doing when it quit ends with it, so phones don't show it running (or typing) for good.
final class InterruptedTaskTests: XCTestCase {
    func testWhatRanWhenHenchQuitIsEndedAndPhonesHearOfIt() throws {
        var thread = LinkThread.main(now: 1_000)
        var task = LinkEvent(id: "t1-task", kind: "task", taskID: "t1", at: 1_000)
        task.status = "running"
        thread.upsert(task)
        var step = LinkEvent(id: "t1-step", kind: "step", taskID: "t1", at: 1_001)
        step.status = "running"
        thread.upsert(step)
        var words = LinkEvent(id: "t1-words", kind: "assistant", taskID: "t1", at: 1_002)
        words.text = "Tomorrow looks"
        words.streaming = true
        thread.upsert(words)
        var earlier = LinkEvent(id: "t0-task", kind: "task", taskID: "t0", at: 900)
        earlier.status = "done"
        thread.upsert(earlier)
        let lastSeq = thread.nextSeq - 1

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hench-interrupted-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try JSONEncoder().encode(thread).write(to: directory.appendingPathComponent("main.json"))

        let loaded = try XCTUnwrap(LinkCoordinator.loadThreads(directory)[LinkThread.mainID])
        let ended = try XCTUnwrap(loaded.event("t1-task"))
        XCTAssertEqual(ended.status, "failed")
        XCTAssertEqual(ended.error, "Hench restarted before it finished.")
        XCTAssertNotNil(ended.endedAt)
        XCTAssertGreaterThan(ended.seq, lastSeq, "a new seq, so phones fetching what's new get it")
        XCTAssertEqual(loaded.event("t1-step")?.status, "failed")
        XCTAssertEqual(loaded.event("t1-words")?.streaming, false)
        XCTAssertEqual(loaded.event("t0-task")?.seq, thread.event("t0-task")?.seq, "finished work is left as it was")

        let again = try XCTUnwrap(LinkCoordinator.loadThreads(directory)[LinkThread.mainID])
        XCTAssertEqual(again.nextSeq, loaded.nextSeq, "saved ended: the next start finds nothing to end")
    }
}
