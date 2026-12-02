import Foundation
import HostKit
import XCTest
@testable import HostEngine

final class TaskStateMachineTests: XCTestCase {
    func testOnlyLegalTransitionsAreAllowed() {
        let all: [TaskStatus] = [.queued, .running, .needsInput, .needsApproval, .complete, .blocked, .failed, .cancelled]
        let legal: Set<String> = [
            "QUEUED>RUNNING", "QUEUED>CANCELLED", "QUEUED>FAILED",
            "RUNNING>NEEDS_INPUT", "RUNNING>NEEDS_APPROVAL", "RUNNING>SUBTASK_COMPLETE", "RUNNING>BLOCKED", "RUNNING>FAILED", "RUNNING>CANCELLED",
            "NEEDS_INPUT>RUNNING", "NEEDS_INPUT>BLOCKED", "NEEDS_INPUT>FAILED", "NEEDS_INPUT>CANCELLED",
            "NEEDS_APPROVAL>RUNNING", "NEEDS_APPROVAL>BLOCKED", "NEEDS_APPROVAL>FAILED", "NEEDS_APPROVAL>CANCELLED",
        ]
        for from in all {
            for to in all {
                let key = "\(from.rawValue)>\(to.rawValue)"
                XCTAssertEqual(TaskStateMachine.canMove(from: from, to: to), legal.contains(key), key)
            }
        }
    }

    func testRecordsRefuseIllegalMovesAndTimestampLegalOnes() throws {
        var record = TaskRecord(id: "t", spec: TaskSpec(goal: "g"), caller: .local, atMs: 100)
        XCTAssertThrowsError(try record.move(to: .complete)) { error in
            XCTAssertEqual((error as? HostError)?.code, .illegalTransition)
        }
        try record.move(to: .running, atMs: 200)
        try record.move(to: .complete, atMs: 300)
        XCTAssertThrowsError(try record.move(to: .running))
        XCTAssertEqual(record.history, [StatusChange(.queued, atMs: 100), StatusChange(.running, atMs: 200), StatusChange(.complete, atMs: 300)])
        XCTAssertEqual(record.startedAtMs, 200)
        XCTAssertEqual(record.finishedAtMs, 300)
    }
}

final class TaskManagerTests: XCTestCase {
    var dir: TemporaryDirectory!

    override func setUp() { dir = TemporaryDirectory("tasks") }
    override func tearDown() { dir.remove() }

    private func manager(_ env: TaskEnvironment? = nil, _ body: @escaping @Sendable (TaskContext) async throws -> TaskOutcome) throws -> TaskManager {
        TaskManager(environment: try env ?? testEnvironment(dir), executor: ClosureExecutor(body))
    }

    private func finished(_ manager: TaskManager, _ id: String) async throws -> TaskReport {
        let report = try await manager.wait(id, until: .terminal, timeout: 5)
        XCTAssertTrue(report.status.isTerminal, "still \(report.status)")
        return report
    }

    private func code(_ error: Error) -> HostError.Code? { (error as? HostError)?.code }

    // MARK: Running and evidence

    func testACompletedTaskCarriesItsEvidence() async throws {
        let env = try testEnvironment(dir)
        let quits = Recorder<Int32>()
        env.undo.register(.quitApp) { undo, _ in if case .quitApp(let pid, _) = undo { quits.append(pid) } }
        let manager = try manager(env) { context in
            context.ledger.record(LedgerEntry(kind: .appLaunched, subject: ["bundle_id": "com.apple.TextEdit"],
                                              undo: .quitApp(pid: 77, bundleID: "com.apple.TextEdit"), cleanupByDefault: true))
            context.log(try action(context, "app_open", ["app": "TextEdit"]), target: "com.apple.TextEdit", decision: "allow")
            context.setOutput(["title": "Untitled"], forStep: "open")
            return .complete(["opened": true])
        }
        let spec = TaskSpec(goal: "Open TextEdit", app: "TextEdit",
                            verification: [CheckSpec(kind: "equals", args: ["step": "open", "path": "title", "expected": "Untitled"])])
        let created = try await manager.create(spec: spec, caller: Caller(.remote, name: "claude"))
        let report = try await finished(manager, created.id)

        XCTAssertEqual(report.status, .complete)
        XCTAssertEqual(report.history.map(\.status), [.queued, .running, .complete])
        XCTAssertEqual(report.history.map(\.atMs), report.history.map(\.atMs).sorted())
        XCTAssertEqual(report.actions.map(\.op), ["app_open"])
        XCTAssertEqual(report.checks.map(\.passed), [true])
        XCTAssertEqual(report.ledger.map(\.undo), ["quit_app"])
        XCTAssertEqual(report.cleanup.map(\.status), [.done])
        XCTAssertEqual(quits.values, [77])
        XCTAssertEqual(report.result, ["opened": true])
        XCTAssertEqual(report.caller, "remote:claude")
        XCTAssertNotNil(report.startedAtMs)
        XCTAssertGreaterThanOrEqual(report.elapsedMs, 0)

        let json = try JSONValue.encode(report)
        for key in ["task_id", "created_at_ms", "started_at_ms", "finished_at_ms", "elapsed_ms"] { XCTAssertNotNil(json[key], key) }
        XCTAssertNotNil(json["actions"]?[0]?["step_id"])
        XCTAssertNotNil(json["actions"]?[0]?["started_at_ms"])
        XCTAssertNotNil(json["checks"]?[0]?["elapsed_ms"])
        XCTAssertNotNil(json["ledger"]?[0]?["cleanup_by_default"])
        XCTAssertNotNil(json["cleanup"]?[0]?["entry_id"])
        XCTAssertNotNil(json["history"]?[0]?["at_ms"])
        XCTAssertFalse(json.jsonString().contains("Ms\""), "no camelCase keys")
        XCTAssertEqual(try json.decode(TaskReport.self), report, "round-trips")

        let audit = try XCTUnwrap(env.audit).records()
        XCTAssertEqual(audit.map(\.op), ["task_create", "task_start", "app_open", "task_finish"])
        XCTAssertEqual(audit.last?.status, "SUBTASK_COMPLETE")
        XCTAssertTrue(try XCTUnwrap(env.audit).verify().ok)
    }

    func testFailedVerificationFailsTheTask() async throws {
        let manager = try manager { _ in .complete() }
        let spec = TaskSpec(goal: "g", verification: [CheckSpec(kind: "file_exists", args: ["path": .string(dir.path("never").path)])])
        let report = try await finished(manager, try await manager.create(spec: spec, caller: .local).id)
        XCTAssertEqual(report.status, .failed)
        XCTAssertEqual(report.error?.code, .checkFailed)
        XCTAssertEqual(report.checks.map(\.passed), [false])
    }

    func testInvalidSpecsAreRefusedUpFront() async throws {
        let manager = try manager { _ in .complete() }
        let bad = [
            TaskSpec(goal: " "),
            TaskSpec(goal: "g", verification: [CheckSpec(kind: "window_exists")]),
            TaskSpec(goal: "g", steps: [StepSpec(op: "act", args: ["x": ["$input": "nope"]])]),
        ]
        for spec in bad {
            do {
                _ = try await manager.create(spec: spec, caller: .local)
                XCTFail("accepted \(spec.goal)")
            } catch { XCTAssertEqual(code(error), .invalidArguments) }
        }
        let listed = await manager.list()
        XCTAssertTrue(listed.isEmpty)
    }

    func testExecutorErrorsMapToStatuses() async throws {
        let manager = try manager { context in
            switch context.spec.goal {
            case "refused": throw HostError(.protectedTarget, "Terminal is protected")
            case "broken": throw HostError(.elementNotFound, "No Send button")
            default: return .blocked(HostError(.consentRequired, "Automation consent needed"))
            }
        }
        for (goal, status, code) in [("refused", TaskStatus.blocked, HostError.Code.protectedTarget),
                                     ("broken", .failed, .elementNotFound), ("blocked", .blocked, .consentRequired)] {
            let report = try await finished(manager, try await manager.create(spec: TaskSpec(goal: goal), caller: .local).id)
            XCTAssertEqual(report.status, status, goal)
            XCTAssertEqual(report.error?.code, code, goal)
        }
    }

    func testMaxActionsIsEnforced() async throws {
        let manager = try manager { context in
            while true { context.log(try action(context, "press")) }
        }
        let report = try await finished(manager, try await manager.create(spec: TaskSpec(goal: "g", maxActions: 3), caller: .local).id)
        XCTAssertEqual(report.status, .failed)
        XCTAssertEqual(report.error?.code, .actionLimit)
        XCTAssertEqual(report.actions.count, 3)
    }

    // MARK: Concurrency and stopping

    func testConcurrencyIsLimited() async throws {
        let env = try testEnvironment(dir) { $0.maxConcurrentTasks = 2 }
        let gate = Gate(), counter = Concurrency()
        let manager = try manager(env) { context in
            counter.enter()
            defer { counter.leave() }
            try await gate.pass(context)
            return .complete()
        }
        var ids: [String] = []
        for n in 0..<4 { ids.append(try await manager.create(spec: TaskSpec(goal: "task \(n)"), caller: .local).id) }
        let statuses = try await ids.asyncMap { try await manager.get($0).status }
        XCTAssertEqual(statuses, [.running, .running, .queued, .queued])
        let activeCount = await manager.activeCount
        XCTAssertEqual(activeCount, 2)
        await waitUntil("both executors running") { counter.running == 2 }
        gate.open()
        for id in ids { _ = try await finished(manager, id) }
        XCTAssertEqual(counter.peak, 2)
    }

    func testCancellingQueuedAndRunningTasks() async throws {
        let env = try testEnvironment(dir) { $0.maxConcurrentTasks = 1 }
        let undone = Recorder<String>()
        env.undo.register(.closeWindow) { _, entry in undone.append(entry.id) }
        let gate = Gate()
        let manager = try manager(env) { context in
            context.ledger.record(LedgerEntry(id: "w-\(context.taskID)", kind: .windowOpened, subject: [:],
                                              undo: .closeWindow(pid: 1, windowID: 2, title: "Doc"), cleanupByDefault: true))
            try await gate.pass(context)
            return .complete()
        }
        let running = try await manager.create(spec: TaskSpec(goal: "a"), caller: .local).id
        let queued = try await manager.create(spec: TaskSpec(goal: "b"), caller: .local).id

        let cancelledQueued = try await manager.cancel(queued)
        XCTAssertEqual(cancelledQueued.status, .cancelled)
        XCTAssertEqual(cancelledQueued.history.map(\.status), [.queued, .cancelled])

        await waitUntil { (try? await manager.get(running).ledger.count) == 1 }
        _ = try await manager.cancel(running)
        let report = try await finished(manager, running)
        XCTAssertEqual(report.status, .cancelled)
        XCTAssertEqual(report.error?.code, .cancelled)
        XCTAssertEqual(undone.values, ["w-\(running)"], "cleanup still runs after a cancel")
        XCTAssertEqual(report.cleanup.first?.status, .done)
    }

    func testKillAllStopsRunningAndQueuedTasks() async throws {
        let env = try testEnvironment(dir) { $0.maxConcurrentTasks = 1 }
        let manager = try manager(env) { context in
            try await Gate().pass(context)
            return .complete()
        }
        let running = try await manager.create(spec: TaskSpec(goal: "a"), caller: .local).id
        let queued = try await manager.create(spec: TaskSpec(goal: "b"), caller: .local).id
        await waitUntil { await manager.activeCount == 1 }
        let stopped = await manager.killAll()
        XCTAssertEqual(Set(stopped), [running, queued])
        for id in [running, queued] {
            let report = try await finished(manager, id)
            XCTAssertEqual(report.status, .cancelled)
            XCTAssertEqual(report.error?.code, .killed)
        }
    }

    func testTimeoutsFailTheTask() async throws {
        let manager = try manager { context in
            try await Gate().pass(context)
            return .complete()
        }
        let id = try await manager.create(spec: TaskSpec(goal: "slow", timeoutS: 0.1), caller: .local).id
        let report = try await finished(manager, id)
        XCTAssertEqual(report.status, .failed)
        XCTAssertEqual(report.error?.code, .timeout)
    }

    // MARK: Questions

    func testAskMovesToNeedsInputAndRespondResumes() async throws {
        let manager = try manager { context in
            let answers = try await context.ask("What is the code?", fields: ["code"], secretFields: ["code"])
            context.log(try action(context, "type_text", ["text": answers["code"] ?? .null]))
            return .complete()
        }
        let id = try await manager.create(spec: TaskSpec(goal: "g"), caller: .local).id
        let waiting = try await manager.wait(id, until: .statusChange, since: .running, timeout: 5)
        let asked = waiting.status == .needsInput ? waiting : try await manager.wait(id, until: .statusChange, timeout: 5)
        XCTAssertEqual(asked.status, .needsInput)
        XCTAssertEqual(asked.question?.fields, ["code"])

        do {
            _ = try await manager.respond(id, .input(["other": "x"]), from: .local)
            XCTFail("accepted an incomplete answer")
        } catch { XCTAssertEqual(code(error), .invalidArguments) }
        do {
            _ = try await manager.respond(id, .approval(approve: true, actionHash: "h", signature: nil), from: .local)
            XCTFail("accepted an approval while waiting for input")
        } catch { XCTAssertEqual(code(error), .staleState) }

        let resumed = try await manager.respond(id, .input(["code": "4242"]), from: .local)
        XCTAssertEqual(resumed.status, .running)
        XCTAssertNil(resumed.question)
        let report = try await finished(manager, id)
        XCTAssertEqual(report.status, .complete)
        XCTAssertEqual(report.actions.first?.args["text"], "[secret]", "secret answers are redacted")
        XCTAssertEqual(report.history.map(\.status), [.queued, .running, .needsInput, .running, .complete])
    }

    func testCancellingWhileWaitingForInput() async throws {
        let manager = try manager { context in
            _ = try await context.ask("Which file?", fields: ["path"])
            return .complete()
        }
        let id = try await manager.create(spec: TaskSpec(goal: "g"), caller: .local).id
        await waitUntil { (try? await manager.get(id).status) == .needsInput }
        _ = try await manager.cancel(id)
        let report = try await finished(manager, id)
        XCTAssertEqual(report.status, .cancelled)
        XCTAssertEqual(report.history.map(\.status), [.queued, .running, .needsInput, .cancelled])
    }

    // MARK: Approvals

    private func approvalManager(_ env: TaskEnvironment) throws -> TaskManager {
        try manager(env) { context in
            try await context.authorize(PolicyRequest(op: "act", opClass: .act, args: ["element": "ax_9"],
                                                      target: PolicyTarget(pid: 10), elementLabel: "Send", elementGuard: "g"))
            context.log(try action(context, "act", ["element": "ax_9"]), target: "com.apple.mail", decision: "approved")
            return .complete()
        }
    }

    func testApprovalsAreOutOfBandAndBoundToTheAction() async throws {
        let env = try testEnvironment(dir) { $0.approvalRequiredRisks = [.send] }
        let manager = try approvalManager(env)
        let planner = Caller(.remote, name: "claude")
        let id = try await manager.create(spec: TaskSpec(goal: "Send it", allowedRisks: [.send]), caller: planner).id
        await waitUntil { (try? await manager.get(id).status) == .needsApproval }
        let pending = try await manager.get(id)
        let approval = try XCTUnwrap(pending.approval)
        XCTAssertTrue(approval.summary.contains("Send"))
        XCTAssertEqual(approval.risks, [.send])

        do {
            _ = try await manager.respond(id, .approval(approve: true, actionHash: approval.actionHash, signature: nil), from: planner)
            XCTFail("the planner approved its own action")
        } catch { XCTAssertEqual(code(error), .permissionDenied) }
        let person = Caller(.local, name: "third-hand-ui")
        do {
            _ = try await manager.respond(id, .approval(approve: true, actionHash: String(repeating: "0", count: 64), signature: nil), from: person)
            XCTFail("approved a different action")
        } catch { XCTAssertEqual(code(error), .approvalMismatch) }

        let resumed = try await manager.respond(id, .approval(approve: true, actionHash: approval.actionHash, signature: nil), from: person)
        XCTAssertNil(resumed.approval)
        let report = try await finished(manager, id)
        XCTAssertEqual(report.status, .complete)
        XCTAssertEqual(report.history.map(\.status), [.queued, .running, .needsApproval, .running, .complete])

        let decisions = try XCTUnwrap(env.audit).records().compactMap(\.decision)
        XCTAssertEqual(decisions, ["needs_approval", "approved", "approved"])
    }

    func testADeniedApprovalBlocksTheTask() async throws {
        let env = try testEnvironment(dir) { $0.approvalRequiredRisks = [.send] }
        let manager = try approvalManager(env)
        let id = try await manager.create(spec: TaskSpec(goal: "Send it"), caller: .remote).id
        await waitUntil { (try? await manager.get(id).status) == .needsApproval }
        _ = try await manager.respond(id, .approval(approve: false, actionHash: nil, signature: nil), from: .local)
        let report = try await finished(manager, id)
        XCTAssertEqual(report.status, .blocked)
        XCTAssertEqual(report.error?.code, .policyDenied)
        XCTAssertTrue(report.actions.isEmpty)
    }

    func testPolicyDenialsBlockAndAreAudited() async throws {
        let env = try testEnvironment(dir)
        let manager = try manager(env) { context in
            try await context.authorize(PolicyRequest(op: "act", opClass: .act, target: PolicyTarget(pid: 11)))
            return .complete()
        }
        let report = try await finished(manager, try await manager.create(spec: TaskSpec(goal: "g"), caller: .local).id)
        XCTAssertEqual(report.status, .blocked)
        XCTAssertEqual(report.error?.code, .protectedTarget)
        let denial = try XCTUnwrap(env.audit).records().first { $0.decision == "deny" }
        XCTAssertEqual(denial?.errorCode, "protected_target")
        XCTAssertEqual(denial?.target, "com.apple.Terminal")
    }

    // MARK: Waiting and events

    func testWaitReturnsTheCurrentReportOnTimeoutAndIsCancellable() async throws {
        let manager = try manager { context in
            try await Gate().pass(context)
            return .complete()
        }
        let id = try await manager.create(spec: TaskSpec(goal: "g"), caller: .local).id
        let start = Date()
        let report = try await manager.wait(id, until: .terminal, timeout: 0.05)
        XCTAssertEqual(report.status, .running)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)

        let waiter = Task { try await manager.wait(id, until: .terminal, timeout: 30) }
        try await Task.sleep(nanoseconds: 20_000_000)
        waiter.cancel()
        do {
            _ = try await waiter.value
            XCTFail("expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        _ = try await manager.cancel(id)
        do {
            _ = try await manager.wait("missing", timeout: 0.01)
            XCTFail()
        } catch { XCTAssertEqual(code(error), .notFound) }
    }

    func testEventsStreamTheTasksLife() async throws {
        let manager = try manager { context in
            context.log(try action(context, "observe"))
            return .complete()
        }
        let stream = manager.events
        let collector = Task { () -> [TaskEvent] in
            var seen: [TaskEvent] = []
            for await event in stream {
                seen.append(event)
                if event.status.isTerminal { break }
            }
            return seen
        }
        let id = try await manager.create(spec: TaskSpec(goal: "g"), caller: .local).id
        let events = await collector.value
        XCTAssertTrue(events.allSatisfy { $0.taskID == id })
        XCTAssertEqual(events.map(\.kind), [.created, .status, .action, .status])
        XCTAssertEqual(events.map(\.status), [.queued, .running, .running, .complete])
        XCTAssertEqual(events[2].detail?["op"], "observe")
    }

    // MARK: Persistence

    func testRecordsPersistWithoutSecretsAndSurviveRestart() async throws {
        let env = try testEnvironment(dir)
        let manager = try manager(env) { context in
            XCTAssertEqual(context.spec.inputs["password"], "hunter2", "the executor gets the real value")
            context.log(try action(context, "type_text", ["text": ["$input": "password"], "typed": "hunter2"]))
            return .complete(["note": "typed hunter2"])
        }
        let spec = TaskSpec(goal: "Sign in", inputs: ["password": "keychain:mail/me", "user": "me"], secretInputs: ["password"],
                            steps: [StepSpec(op: "type_text", args: ["text": ["$input": "password"]])])
        let id = try await manager.create(spec: spec, caller: .local).id
        let report = try await finished(manager, id)
        XCTAssertEqual(report.status, .complete)
        XCTAssertEqual(report.actions.first?.args["typed"], "[secret]")
        XCTAssertEqual(report.result, ["note": "typed [secret]"])

        for folder in ["tasks", "audit", "ledgers"] {
            let files = try FileManager.default.subpathsOfDirectory(atPath: dir.path(folder).path)
            for file in files {
                let text = (try? String(contentsOf: dir.path(folder).appendingPathComponent(file), encoding: .utf8)) ?? ""
                XCTAssertFalse(text.contains("hunter2"), "\(folder)/\(file) holds the secret")
            }
        }
        let stored = try JSONValue.parse(String(contentsOf: dir.path("tasks/\(id).json"), encoding: .utf8))
        XCTAssertEqual(stored["spec"]?["inputs"]?["password"], "[secret]")
        XCTAssertEqual(stored["spec"]?["inputs"]?["user"], "me")

        let restarted = try self.manager(env) { _ in .complete() }
        let reloaded = try await restarted.get(id)
        XCTAssertEqual(reloaded.status, .complete)
        XCTAssertEqual(reloaded.actions.count, 1)
    }

    func testACrashedTaskFailsOnRestartAndItsLedgerIsCleanedUp() async throws {
        let env = try testEnvironment(dir)
        let first = try manager(env) { context in
            context.ledger.record(LedgerEntry(id: "app", kind: .appLaunched, subject: [:], undo: .quitApp(pid: 5, bundleID: nil), cleanupByDefault: true))
            try await Gate().pass(context)
            return .complete()
        }
        let id = try await first.create(spec: TaskSpec(goal: "g"), caller: .local).id
        await waitUntil { (try? await first.get(id).ledger.count) == 1 }

        // A second manager on the same folders sees what a relaunch would.
        let quits = Recorder<String>()
        env.undo.register(.quitApp) { _, entry in quits.append(entry.id) }
        let relaunched = try manager(env) { _ in .complete() }
        let report = try await relaunched.get(id)
        XCTAssertEqual(report.status, .failed)
        XCTAssertEqual(report.error?.code, .internalError)
        let recovered = await relaunched.recoverUnfinishedLedgers()
        XCTAssertEqual(recovered[id]?.map(\.status), [.done])
        XCTAssertEqual(quits.values, ["app"])
        let afterRecovery = try await relaunched.get(id)
        XCTAssertEqual(afterRecovery.cleanup.map(\.status), [.done])
        _ = try await first.cancel(id)
    }

    func testFinishedRecordsExpire() async throws {
        var env = try testEnvironment(dir)
        env.recordTTL = 0.05
        let manager = try manager(env) { _ in .complete() }
        let id = try await manager.create(spec: TaskSpec(goal: "g"), caller: .local).id
        _ = try await finished(manager, id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path("tasks/\(id).json").path))
        try await Task.sleep(nanoseconds: 100_000_000)
        let listed = await manager.list()
        XCTAssertTrue(listed.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path("tasks/\(id).json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: Ledger.url(for: id, root: env.ledgerRoot).path))
        do {
            _ = try await manager.get(id)
            XCTFail()
        } catch { XCTAssertEqual(code(error), .notFound) }
    }

    func testListFiltersNewestFirst() async throws {
        let manager = try manager { context in
            if context.spec.goal == "fail" { throw HostError(.commandFailed, "no") }
            return .complete()
        }
        let a = try await manager.create(spec: TaskSpec(goal: "ok"), caller: .local).id
        let b = try await manager.create(spec: TaskSpec(goal: "fail"), caller: .remote).id
        _ = try await finished(manager, a)
        _ = try await finished(manager, b)
        let failed = await manager.list(TaskFilter(statuses: [.failed]))
        XCTAssertEqual(failed.map(\.taskID), [b])
        let remote = await manager.list(TaskFilter(caller: .remote))
        XCTAssertEqual(remote.map(\.goal), ["fail"])
        let limited = await manager.list(TaskFilter(limit: 1))
        XCTAssertEqual(limited.count, 1)
    }

    func testKeptChangesCanBeUndoneAfterTheTask() async throws {
        let env = try testEnvironment(dir)
        let deleted = Recorder<String>()
        env.undo.register(.deleteFile) { undo, _ in if case .deleteFile(let path) = undo { deleted.append(path) } }
        let manager = try manager(env) { context in
            context.ledger.record(LedgerEntry(id: "file", kind: .fileCreated, subject: ["path": "/tmp/r.txt"],
                                              undo: .deleteFile(path: "/tmp/r.txt"), cleanupByDefault: false))
            return .complete()
        }
        let id = try await manager.create(spec: TaskSpec(goal: "Write the report"), caller: .local).id
        let report = try await finished(manager, id)
        XCTAssertEqual(report.cleanup.map(\.status), [.kept])
        XCTAssertEqual(report.undoable, ["file"])

        let undone = try await manager.undo(id, entryIDs: ["file"])
        XCTAssertEqual(deleted.values, ["/tmp/r.txt"])
        XCTAssertTrue(undone.undoable.isEmpty)
    }
}

extension Sequence {
    func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var results: [T] = []
        for element in self { results.append(try await transform(element)) }
        return results
    }
}
