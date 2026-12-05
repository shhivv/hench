import HenchLink
import XCTest
@testable import Hench

/// How Hench's window reads a thread: the phone's fold (Mobile/src/state/fold.ts), kept to work on this computer.
final class WorkFoldTests: XCTestCase {
    private let t0: Int64 = 1_700_000_000_000
    private var seq: Int64 = 0

    private func next() -> Int64 {
        seq += 1
        return t0 + seq
    }

    private func user(_ id: String, _ text: String, task: String?) -> LinkEvent {
        var event = LinkEvent(id: id, kind: "user", taskID: task, at: next())
        event.text = text
        return event
    }

    private func said(_ id: String, _ task: String, _ text: String, streaming: Bool = false) -> LinkEvent {
        var event = LinkEvent(id: id, kind: "assistant", taskID: task, at: next())
        event.text = text
        event.streaming = streaming
        return event
    }

    private func task(_ task: String, _ status: String, endedAt: Int64? = nil, error: String? = nil) -> LinkEvent {
        var event = LinkEvent(id: "\(task)-task", kind: "task", taskID: task, at: next())
        event.status = status
        event.startedAt = t0
        event.endedAt = endedAt
        event.error = error
        return event
    }

    private func step(_ id: String, _ task: String, _ status: String, app: String = "Mail", title: String? = nil,
                      tool: String = "act") -> LinkEvent {
        var event = LinkEvent(id: id, kind: "step", taskID: task, at: next())
        event.tool = tool
        event.title = title ?? id
        event.app = LinkApp(name: app, bundleID: "com.example.\(app.lowercased())")
        event.status = status
        return event
    }

    private func approval(_ id: String, _ task: String, _ status: String, title: String = "Send in Mail?") -> LinkEvent {
        var event = LinkEvent(id: id, kind: "approval", taskID: task, at: next())
        event.approvalID = "ap-\(id)"
        event.title = title
        event.risks = ["send"]
        event.status = status
        event.expiresAt = t0 + 300_000
        return event
    }

    private func thread(_ events: [LinkEvent], id: String = LinkThread.mainID) -> LinkThread {
        var thread = LinkThread(id: id, title: "Hench", kind: id == LinkThread.mainID ? "main" : "side", now: t0)
        thread.events = events
        return thread
    }

    private func records(_ events: [LinkEvent]) -> [WorkRecord] {
        WorkFold.records(in: thread(events))
    }

    private var emailSam: [LinkEvent] {
        var failed = step("s2", "T1", "failed", title: "Clicking “Cc”")
        failed.error = "The button was not found."
        return [
            user("u1", "Email Sam that I’m running late", task: "T1"),
            task("T1", "done", endedAt: t0 + 41_000),
            said("a1", "T1", "Writing it now."),
            step("s1", "T1", "done", title: "Opening Mail"),
            failed,
            approval("p1", "T1", "approved"),
            step("s3", "T1", "changed", title: "Clicking “Send”"),
            said("a2", "T1", "Sent."),
        ]
    }

    func testATasksStepsAndApprovalsAreOnePieceOfWork() throws {
        let work = try XCTUnwrap(records(emailSam).first)
        XCTAssertEqual(records(emailSam).count, 1)
        XCTAssertEqual(work.request, "Email Sam that I’m running late")
        XCTAssertEqual(work.entries.map(\.id), ["s1", "s2", "p1", "s3"])
        XCTAssertEqual(work.steps.map(\.id), ["s1", "s2", "s3"])
        XCTAssertEqual(work.state, .done)
        XCTAssertEqual(work.apps.map(\.name), ["Mail"])
        XCTAssertEqual(work.durationMs, 41_000)
        XCTAssertEqual(work.opening, "Writing it now.", "Hench's words before its first step")
        XCTAssertEqual(work.reply, "Sent.", "and after its last, once it ended")
        XCTAssertNil(work.note)
        XCTAssertNil(work.pending)
        XCTAssertEqual(WorkText.line(work), "Done in Mail · 3 steps")
    }

    func testAStepThatFailedInWorkThatFinishedWasWorkedAround() throws {
        let failed = try XCTUnwrap(records(emailSam).first?.steps[1])
        XCTAssertEqual(StepLook(failed, in: .done), .workedAround)
        XCTAssertEqual(StepLook(failed, in: .working), .retrying)
        XCTAssertEqual(StepLook(failed, in: .waiting), .retrying)
        XCTAssertEqual(StepLook(failed, in: .failed), .failed)
        XCTAssertEqual(StepLook(failed, in: .stopped), .stopped)
        XCTAssertEqual(StepLook(step("x", "T", "changed"), in: .done), .done)
        XCTAssertEqual(StepLook(step("y", "T", "running"), in: .stopped), .stopped, "a step running when the work ended didn't happen")
        XCTAssertEqual(StepLook(step("z", "T", "running"), in: .working), .running)
    }

    func testWorkWaitingForAnApprovalFollowsTheRunningStep() throws {
        let work = try XCTUnwrap(records([
            user("u1", "Order the book", task: "T2"),
            task("T2", "running"),
            step("s1", "T2", "done", app: "Safari", title: "Opening Safari"),
            step("s2", "T2", "running", app: "Safari", title: "Clicking “Place order”"),
            approval("p1", "T2", "pending", title: "Buy in Safari?"),
        ]).first)
        XCTAssertEqual(work.state, .waiting)
        XCTAssertTrue(work.isLive)
        XCTAssertEqual(work.pending?.approvalID, "ap-p1")
        XCTAssertEqual(work.current?.id, "s2")
        XCTAssertNil(work.endedAt)
        XCTAssertEqual(WorkText.outcome(work), "Waiting for you")
        XCTAssertEqual(WorkText.line(work), "Buy in Safari?")
    }

    func testWordsBetweenStepsNarrateAndOnlyTheNewestShowsWhileItWorks() throws {
        func narrated(_ status: String) -> [LinkEvent] {
            [
                user("u1", "Make a tiny cube in Blender", task: "T4"),
                task("T4", status),
                said("a1", "T4", "On it, making a tiny cube in Blender."),
                step("s1", "T4", "done", app: "Blender", title: "Pressing Esc"),
                said("a2", "T4", "Popup gone. Clearing the splash now."),
                step("s2", "T4", "done", app: "Blender", title: "Clicking Add"),
                said("a3", "T4", "I added a tiny cube."),
            ]
        }
        let working = try XCTUnwrap(records(narrated("running")).first)
        XCTAssertEqual(working.state, .working)
        XCTAssertEqual(working.note, "I added a tiny cube.")
        XCTAssertNil(working.reply)
        XCTAssertEqual(working.opening, "On it, making a tiny cube in Blender.")
        XCTAssertEqual(WorkText.line(working), "I added a tiny cube.", "the list shows the narration, which reads better than the step")

        let done = try XCTUnwrap(records(narrated("done")).first)
        XCTAssertNil(done.note)
        XCTAssertEqual(done.reply, "I added a tiny cube.")
        XCTAssertFalse([done.opening, done.reply].contains("Popup gone. Clearing the splash now."), "narration is not a message")
    }

    func testTheNextStepReplacesOldWords() throws {
        let work = try XCTUnwrap(records([
            task("T5", "running"),
            step("s1", "T5", "done", app: "Blender", title: "Pressing Esc"),
            said("a1", "T5", "Splash cleared."),
            step("s2", "T5", "running", app: "Blender", title: "Clicking Add"),
        ]).first)
        XCTAssertNil(work.note)
        XCTAssertEqual(work.current?.title, "Clicking Add")
        XCTAssertEqual(WorkText.line(work), "Clicking Add")
    }

    func testWorkWithARunningStepAndNoTaskYetIsWorking() throws {
        let work = try XCTUnwrap(records([step("s", "T3", "running")]).first)
        XCTAssertEqual(work.state, .working)
        XCTAssertNil(work.durationMs)
        XCTAssertEqual(work.request, "Hench", "with no message, the thread's title")
    }

    func testStepsWhoseResultHenchSaysInWordsAreNotWork() {
        // The phone's QUIET_TOOLS (Mobile/src/link/protocol.ts): the same list here.
        XCTAssertEqual(LinkThread.quietTools, ["follow_up", "morning_brief", "reminders_create", "iphone_timer", "iphone_alarm", "iphone_location",
                                               "iphone_open", "maps_search", "maps_directions", "weather"])
        for tool in LinkThread.quietTools {
            XCTAssertTrue(records([
                user("u1", "Set a timer for 10 minutes", task: "T1"),
                task("T1", "done", endedAt: t0 + 2000),
                step("q1", "T1", "done", app: "Hench", title: "Doing it", tool: tool),
                said("a1", "T1", "Done, 10 minutes."),
            ]).isEmpty, "\(tool) is not work on this computer")
        }
        let mixed = records([
            task("T1", "done", endedAt: t0 + 2000),
            step("q1", "T1", "done", app: "Hench", tool: "weather"),
            step("s1", "T1", "done", app: "Calendar"),
        ])
        XCTAssertEqual(mixed.first?.entries.map(\.id), ["s1"], "a quiet step doesn't show inside work either")
    }

    func testOnlySearchingTheWebIsNotWorkButSearchesStayInsideWork() {
        XCTAssertTrue(records([
            user("u1", "Weather in SF?", task: "T1"),
            task("T1", "done", endedAt: t0 + 3000),
            step("w1", "T1", "done", app: "Web", tool: "web_search"),
            said("a1", "T1", "64° and foggy."),
        ]).isEmpty)
        let work = records([
            user("u1", "Find the restaurant and email Sam", task: "T1"),
            task("T1", "running"),
            step("w1", "T1", "done", tool: "WebSearch"),
            step("s1", "T1", "running", app: "Mail", title: "Opening Mail"),
        ])
        XCTAssertEqual(work.first?.steps.map(\.id), ["w1", "s1"])
    }

    func testWordsOnlyAreNotWorkButShowAsAnswering() {
        let events = [user("u1", "hello there", task: "T1"), task("T1", "running"), said("a1", "T1", "Hey!", streaming: true)]
        let threads = [thread(events)]
        let found = WorkFold.records(in: threads)
        XCTAssertTrue(found.isEmpty)
        XCTAssertEqual(WorkFold.answering(in: threads, records: found), "hello there")
        let done = [thread([user("u1", "hello there", task: "T1"), task("T1", "done", endedAt: t0 + 900), said("a1", "T1", "Hey!")])]
        XCTAssertNil(WorkFold.answering(in: done, records: []))
    }

    func testTheMessagesItAnsweredAreTheRequest() throws {
        let work = try XCTUnwrap(records([
            user("u1", "also my calendar", task: "T1"),
            user("u2", "and reminders", task: "T1"),
            task("T1", "done", endedAt: t0 + 5000),
            step("s1", "T1", "done", app: "Calendar"),
        ]).first)
        XCTAssertEqual(work.request, "also my calendar\nand reminders")
        XCTAssertEqual(WorkText.title(work.request), "also my calendar")
    }

    func testFailedWorkSaysWhyAndKeepsItsWarnings() throws {
        var notice = LinkEvent(id: "T1-locked", kind: "notice", taskID: "T1", at: next())
        notice.level = "warning"
        notice.text = "Your Mac's screen is locked."
        let work = try XCTUnwrap(records([
            user("u1", "Open my notes", task: "T1"),
            task("T1", "failed", endedAt: t0 + 8000, error: "Claude Code stopped."),
            notice,
            step("s1", "T1", "failed", app: "Notes"),
        ]).first)
        XCTAssertEqual(work.state, .failed)
        XCTAssertEqual(work.error, "Claude Code stopped.")
        XCTAssertEqual(work.notices.map(\.id), ["T1-locked"])
        XCTAssertEqual(WorkText.outcome(work), "Couldn’t finish in Notes")
    }

    func testWhatIsLiveComesFirstThenTheNewestAcrossThreads() {
        var older = task("T1", "done", endedAt: t0 + 10)
        older.startedAt = t0
        var newer = task("T2", "stopped", endedAt: t0 + 5000)
        newer.startedAt = t0 + 4000
        var live = task("T3", "running")
        live.startedAt = t0 + 100
        let main = thread([older, step("a", "T1", "done"), newer, step("b", "T2", "done")])
        let side = thread([live, step("c", "T3", "running")], id: "side-1")
        let found = WorkFold.records(in: [main, side])
        XCTAssertEqual(found.map(\.taskID), ["T3", "T2", "T1"])
        XCTAssertEqual(found.first?.threadID, "side-1")
    }

    func testWorkStillMarkedRunningAfterHenchQuitIsStopped() throws {
        let threads = [thread([user("u1", "Tidy my desktop", task: "T1"), task("T1", "running"), step("s1", "T1", "running", app: "Finder")])]
        let interrupted = WorkFold.interrupted(in: threads, running: nil)
        XCTAssertEqual(interrupted, ["T1"])
        XCTAssertTrue(WorkFold.interrupted(in: threads, running: "T1").isEmpty, "what still runs is not interrupted")
        let work = try XCTUnwrap(WorkFold.records(in: threads, interrupted: interrupted).first)
        XCTAssertEqual(work.state, .stopped)
        XCTAssertFalse(work.isLive)
        XCTAssertEqual(StepLook(work.steps[0], in: work.state), .stopped)
        XCTAssertNil(WorkFold.answering(in: threads, records: [], interrupted: interrupted))
    }

    func testWorkWaitingForTheComputerToUnlockIsLiveAndHasNotEnded() throws {
        let events = [
            user("u1", "Export my deck as a PDF", task: "t1"),
            step("s1", "t1", "done", app: "Keynote", title: "Opening Keynote"),
            task("t1", "waiting"),
        ]
        let record = try XCTUnwrap(records(events).first)
        XCTAssertEqual(record.state, .locked)
        XCTAssertTrue(record.isLive, "it shows Stop and stays at the top")
        XCTAssertNil(record.endedAt, "it hasn't ended, so no duration")
        XCTAssertNil(record.reply)
        XCTAssertEqual(WorkText.line(record), "Waiting for this computer to be unlocked")
        XCTAssertFalse(WorkFold.interrupted(in: [thread(events)], running: nil).contains("t1"), "waiting isn't left running")
    }

    func testHowWorkReads() throws {
        var work = try XCTUnwrap(records(emailSam).first)
        work.apps = []
        XCTAssertEqual(WorkText.outcome(work), "Done")
        work.apps = [LinkApp(name: "Mail"), LinkApp(name: "Safari")]
        XCTAssertEqual(WorkText.outcome(work), "Done in Mail and Safari")
        work.state = .failed
        work.apps.append(LinkApp(name: "Finder"))
        XCTAssertEqual(WorkText.outcome(work), "Couldn’t finish in Mail, Safari and one more app")
        work.state = .stopped
        XCTAssertEqual(WorkText.outcome(work), "Stopped")
        work.state = .working
        work.apps = [LinkApp(name: "Mail")]
        XCTAssertEqual(WorkText.outcome(work), "Working in Mail")
        XCTAssertEqual(WorkText.stepCount(1), "1 step")
        XCTAssertEqual(WorkText.duration(41_000), "41s")
        XCTAssertEqual(WorkText.duration(125_000), "2m 5s")
        XCTAssertEqual(WorkText.duration(120_000), "2m")
        XCTAssertEqual(WorkText.duration(3_840_000), "1h 4m")
        XCTAssertEqual(WorkText.clock(7_400), "0:07")
        XCTAssertEqual(WorkText.clock(750_000), "12:30")
        XCTAssertEqual(WorkText.approval("denied"), "You didn’t allow it")
        XCTAssertEqual(WorkText.approval("expired"), "No answer in time")
    }
}
