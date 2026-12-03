import CoreGraphics
import Foundation
import HostEngine
import HostKit
import MacSystem

/// Aero Link's center: answers paired phones, runs their tasks with the planner (Claude Code driving Aero SDK),
/// relays approvals both ways, and sends the live view of the window being worked in.
public actor LinkCoordinator: LinkServerDelegate {
    public nonisolated let server: LinkServer
    public nonisolated let pairing: PairingStore
    private let host: ActionHost
    private let threadsDirectory: URL
    private let plannerDirectory: URL
    private let aeroExecutable: String
    private let version: String
    private let model: String
    private let apiKey: @Sendable () -> String?
    /// A planner executable to use instead of finding Claude Code (tests).
    private let plannerOverride: String?

    private var threads: [String: LinkThread] = [:]
    private var running: RunningTask?
    private var claudePath: String?
    private var planner: LinkPlannerStatus
    private var lastStatus: LinkStatus?
    /// Approvals shown on phones: where each one's event lives.
    private var shownApprovals: [String: (threadID: String, eventID: String)] = [:]
    private var pendingSaves: Set<String> = []
    private var loops: [Task<Void, Never>] = []

    struct RunningTask {
        let taskID: String
        let threadID: String
        let process: PlannerProcess
        let startedAt: Int64
        var describer: StepDescriber
        var steps: [String: (eventID: String, tool: String, input: JSONValue, started: Date)] = [:]
        var lastStep: (eventID: String, foldKey: String?)?
        var stepCount = 0
        var texts: [String: String] = [:]
        var liveTarget: (pid: Int32?, windowID: UInt32?)?
        var lastFrame: Int?
        var frameSeq = 0
        var finalResult: String?
        var finalError: String?
        var toldScreenRecording = false
        /// Keeps the Mac from idle sleep while the task runs.
        let activity: NSObjectProtocol
    }

    /// `directory` keeps paired phones, threads and the planner's working folder.
    public init(host: ActionHost, identity: LinkIdentity, directory: URL, aeroExecutable: String, version: String,
                model: String = "claude-opus-5-5", apiKey: @escaping @Sendable () -> String? = { nil }, plannerOverride: String? = nil) {
        self.host = host
        self.plannerOverride = plannerOverride
        self.aeroExecutable = aeroExecutable
        self.version = version
        self.model = model
        self.apiKey = apiKey
        threadsDirectory = directory.appendingPathComponent("threads", isDirectory: true)
        plannerDirectory = directory.appendingPathComponent("planner", isDirectory: true)
        pairing = PairingStore(directory: directory)
        server = LinkServer(identity: identity, pairing: pairing, macID: Self.macID(in: directory),
                            macName: Host.current().localizedName ?? "Mac")
        planner = LinkPlannerStatus(available: false, signedIn: false, model: model, detail: "Checking Claude Code on this Mac…")
        threads = Self.loadThreads(threadsDirectory)
    }

    public func start() {
        server.delegate = self
        server.start()
        loops = [
            repeating(every: 0.4) { await $0.watchApprovals() },
            repeating(every: 1.0 / 3.0) { await $0.sendLiveFrame() },
            repeating(every: 2) { await $0.broadcastStatusIfChanged() },
            repeating(every: 60) { await $0.refreshPlanner() },
        ]
    }

    public func stop() {
        loops.forEach { $0.cancel() }
        loops = []
        running?.process.stop()
        server.stop()
        for id in threads.keys { save(id) }
    }

    private func repeating(every seconds: Double, _ body: @escaping @Sendable (LinkCoordinator) async -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await body(self)
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
        }
    }

    // MARK: Pairing, for the Mac's window

    /// A new pairing link for the QR code (the code in it works once, for five minutes), or nil before listening.
    public nonisolated func pairingLink() -> (url: String, expires: Date)? {
        guard let port = server.port else { return nil }
        let (code, expires) = pairing.newCode()
        var components = URLComponents()
        components.scheme = "aero"
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "v", value: "\(LinkServer.protocolVersion)"),
            URLQueryItem(name: "id", value: server.macID),
            URLQueryItem(name: "n", value: server.macName),
            URLQueryItem(name: "h", value: LinkAddresses.current().joined(separator: ",")),
            URLQueryItem(name: "p", value: "\(port)"),
            URLQueryItem(name: "fp", value: server.identity.fingerprint),
            URLQueryItem(name: "c", value: code),
        ] + server.relayPairingItems
        guard let url = components.url?.absoluteString else { return nil }
        return (url, expires)
    }

    public nonisolated func revoke(deviceID: String) {
        pairing.revoke(deviceID)
        server.disconnect(deviceID: deviceID)
    }

    public var plannerStatus: LinkPlannerStatus { planner }

    // MARK: LinkServerDelegate

    public nonisolated func linkServer(_ server: LinkServer, request type: String, body: [String: Any], from device: PairedDevice,
                                       connection: UUID) async throws -> Any {
        try await handle(type, JSONValue(any: body), device: device, connection: connection).any
    }

    public nonisolated func linkServer(_ server: LinkServer, connected device: PairedDevice, connection: UUID) {
        Task { await self.greet(connection) }
    }

    public nonisolated func linkServer(_ server: LinkServer, closed connection: UUID) {}

    private func greet(_ connection: UUID) {
        server.send(["type": "status", "status": LinkWire.object(status())], toConnection: connection)
    }

    private func handle(_ type: String, _ body: JSONValue, device: PairedDevice, connection: UUID) async throws -> JSONValue {
        switch type {
        case "ping":
            return ["at": .number(Double(LinkClock.nowMs()))]
        case "status":
            return try JSONValue.encode(status())
        case "threads.list":
            let limit = max(1, min(body["limit"]?.intValue ?? 50, 200))
            let summaries = threads.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(limit).map(\.summary)
            return ["threads": try JSONValue.encode(Array(summaries))]
        case "thread.get":
            let thread = try thread(body)
            return JSONValue(any: thread.wire)
        case "thread.delete":
            let thread = try thread(body)
            if running?.threadID == thread.id { running?.process.stop() }
            threads[thread.id] = nil
            try? FileManager.default.removeItem(at: threadURL(thread.id))
            return [:]
        case "task.start":
            let text = (body["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw LinkError.invalid("Say what you want done.") }
            guard text.count <= 8000 else { throw LinkError.invalid("That request is too long.") }
            return try await startTask(text, threadID: body["thread_id"]?.stringValue)
        case "task.stop":
            guard let run = running, run.taskID == body["task_id"]?.stringValue else { throw LinkError.notFound("That task is not running.") }
            run.process.stop()
            return [:]
        case "approval.respond":
            guard let id = body["approval_id"]?.stringValue, let decision = body["decision"]?.stringValue,
                  decision == "approve" || decision == "deny" else {
                throw LinkError.invalid("approval.respond needs approval_id and a decision of approve or deny")
            }
            try await respond(id, approve: decision == "approve", device: device)
            return [:]
        case "live.watch":
            server.setWatching(connection, true)
            running?.lastFrame = nil
            return [:]
        case "live.unwatch":
            server.setWatching(connection, false)
            return [:]
        case "device.unpair":
            // The phone is forgetting this Mac: forget it here too, so it leaves the Mac's list of paired iPhones and
            // its token stops working. The connection closes once this answer has had time to reach it.
            pairing.revoke(device.id)
            let server = server
            Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                server.disconnect(deviceID: device.id)
            }
            return [:]
        default:
            throw LinkError.invalid("Unknown request \(type)")
        }
    }

    private func thread(_ body: JSONValue) throws -> LinkThread {
        guard let id = body["thread_id"]?.stringValue, let thread = threads[id] else { throw LinkError.notFound("That conversation no longer exists.") }
        return thread
    }

    // MARK: Status

    func status() -> LinkStatus {
        let permissions = PermissionsReport.current()
        return LinkStatus(
            mac: .init(id: server.macID, name: server.macName), version: version,
            permissions: .init(accessibility: permissions.accessibility, screenRecording: permissions.screenRecording,
                               inputMonitoring: permissions.inputMonitoring),
            planner: planner, busy: running != nil,
            runningTask: running.map { .init(taskID: $0.taskID, threadID: $0.threadID) }
        )
    }

    private func broadcastStatusIfChanged() {
        let current = status()
        guard current != lastStatus else { return }
        lastStatus = current
        server.broadcast(["type": "status", "status": LinkWire.object(current)])
    }

    /// Finds Claude Code and checks its sign-in, off the actor (it runs a command).
    func refreshPlanner() async {
        if let plannerOverride {
            claudePath = plannerOverride
            planner = LinkPlannerStatus(available: true, signedIn: true, model: model, detail: nil)
            return
        }
        let key = apiKey()
        let found = await Task.detached { () -> (String?, Bool, String?) in
            guard let path = ClaudeCode.locate() else { return (nil, false, nil) }
            let auth = ClaudeCode.signedIn(path)
            return (path, auth.signedIn, auth.method)
        }.value
        claudePath = found.0
        let usesKey = key?.isEmpty == false
        if found.0 == nil {
            planner = LinkPlannerStatus(available: false, signedIn: false, model: model,
                                        detail: "Install Claude Code on your Mac so Aero can plan tasks (claude.com/claude-code).")
        } else if !found.1 && !usesKey {
            planner = LinkPlannerStatus(available: false, signedIn: false, model: model,
                                        detail: "Sign in to Claude Code on your Mac: run claude in Terminal and type /login.")
        } else {
            planner = LinkPlannerStatus(available: true, signedIn: true, model: model, detail: nil)
        }
    }

    // MARK: Tasks

    private func startTask(_ text: String, threadID: String?) async throws -> JSONValue {
        guard running == nil else { throw LinkError("busy", "Aero is already working on something. Stop it or wait for it to finish.") }
        if !planner.available { await refreshPlanner() }
        guard planner.available, let claude = claudePath else {
            throw LinkError("planner_unavailable", planner.detail ?? "Claude Code is not ready on your Mac.")
        }
        guard running == nil else { throw LinkError("busy", "Aero is already working on something.") }
        var thread: LinkThread
        if let threadID {
            guard let existing = threads[threadID] else { throw LinkError.notFound("That conversation no longer exists.") }
            thread = existing
        } else {
            thread = LinkThread(title: Self.title(for: text))
        }
        let taskID = UUID().uuidString.lowercased()
        let resume = thread.plannerSession != nil
        let session = thread.plannerSession ?? UUID().uuidString.lowercased()
        let configuration = PlannerConfiguration(claudePath: claude, aeroExecutable: aeroExecutable, model: model,
                                                 workingDirectory: plannerDirectory, apiKey: apiKey())
        let process = try PlannerProcess(configuration: configuration, request: text, session: session, resume: resume)
        thread.plannerSession = session
        thread.status = "running"
        threads[thread.id] = thread
        let now = LinkClock.nowMs()
        // The person is away from the Mac: it must not fall asleep halfway through their task.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Running a task sent from Aero on iPhone")
        running = RunningTask(taskID: taskID, threadID: thread.id, process: process, startedAt: now,
                              describer: StepDescriber(lookUpApp: { pid in RunningApps.info(pid).map { ($0.name, $0.bundleID) } }),
                              activity: activity)
        emit(.user(text, taskID: taskID), in: thread.id)
        var task = LinkEvent(id: "\(taskID)-task", kind: "task", taskID: taskID)
        task.status = "running"
        task.startedAt = now
        emit(task, in: thread.id)
        warnAboutTheMac(taskID: taskID, threadID: thread.id)
        save(thread.id)
        broadcastStatusIfChanged()
        Task { await self.pump(process, taskID: taskID) }
        return ["thread_id": .string(thread.id), "task_id": .string(taskID)]
    }

    /// Tells the phone what will keep Aero from working, before it fails on it.
    private func warnAboutTheMac(taskID: String, threadID: String) {
        let permissions = PermissionsReport.current()
        if !permissions.accessibility {
            emit(.notice("\(taskID)-accessibility", "warning",
                         "Aero can't use apps on your Mac until it has Accessibility permission. On the Mac: System Settings › Privacy & Security › Accessibility › Aero.",
                         taskID: taskID, settingsPane: "accessibility"), in: threadID)
        }
        if Self.screenLocked() {
            emit(.notice("\(taskID)-locked", "warning", "Your Mac's screen is locked, so Aero can't see its windows until it's unlocked.",
                         taskID: taskID), in: threadID)
        }
    }

    private func pump(_ process: PlannerProcess, taskID: String) async {
        var parser = PlannerStreamParser()
        do {
            for try await line in process.lines {
                for update in parser.consume(line) { await apply(update, taskID: taskID) }
            }
        } catch {}
        let exit = await process.waitForExit()
        finish(taskID, exit: exit)
    }

    private func apply(_ update: PlannerUpdate, taskID: String) async {
        guard var run = running, run.taskID == taskID else { return }
        defer { if running?.taskID == taskID { running = run } }
        switch update {
        case .started(let aeroConnected):
            if !aeroConnected {
                emit(.notice("\(taskID)-sdk", "error", "Aero SDK did not start for the planner, so it can't act on the Mac. Open Aero on the Mac and try again.",
                             taskID: taskID), in: run.threadID)
            }
        case .textStarted:
            break
        case .textDelta(let id, let text):
            run.texts[id, default: ""] += text
            emitText(id, run.texts[id] ?? "", streaming: true, run: run)
        case .textEnded(let id, let text):
            run.texts[id] = text
            emitText(id, text, streaming: false, run: run)
        case .toolStarted(let id, let tool, let input):
            let step = run.describer.describe(tool: tool, input: input)
            let eventID: String
            if let fold = step.foldKey, let last = run.lastStep, last.foldKey == fold {
                eventID = last.eventID
            } else {
                run.stepCount += 1
                eventID = "\(taskID)-step-\(run.stepCount)"
            }
            run.lastStep = (eventID, step.foldKey)
            run.steps[id] = (eventID, tool, input, Date())
            var event = LinkEvent(id: eventID, kind: "step", taskID: taskID)
            event.tool = StepDescriber.bareName(tool)
            event.title = step.title
            event.detail = step.detail
            event.app = step.app
            event.windowID = step.windowID
            event.status = "running"
            emit(event, in: run.threadID)
            if let window = run.describer.window(of: input, output: nil) { run.liveTarget = window }
        case .toolFinished(let id, let output, let isError):
            guard let call = run.steps.removeValue(forKey: id) else { return }
            let parsed = output.data(using: .utf8).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
            run.describer.learn(tool: call.tool, input: call.input, output: parsed)
            if !isError, let window = run.describer.window(of: call.input, output: parsed) { run.liveTarget = window }
            guard var event = threads[run.threadID]?.event(call.eventID) else { return }
            if isError {
                event.status = "failed"
                event.error = Self.errorText(output, parsed)
            } else {
                let status = parsed?["status"]?.stringValue
                event.status = status == "changed" || status == "stale" ? "changed" : "done"
                event.error = nil
            }
            event.elapsedMs = Int(Date().timeIntervalSince(call.started) * 1000)
            event.at = LinkClock.nowMs()
            emit(event, in: run.threadID)
        case .finished(let result, let error):
            run.finalResult = result
            run.finalError = error
        }
    }

    private func emitText(_ blockID: String, _ text: String, streaming: Bool, run: RunningTask) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let eventID = "\(run.taskID)-text-\(blockID)"
        guard !trimmed.isEmpty || threads[run.threadID]?.event(eventID) != nil else { return }
        var event = LinkEvent(id: eventID, kind: "assistant", taskID: run.taskID)
        event.text = trimmed
        event.streaming = streaming
        emit(event, in: run.threadID)
    }

    private func finish(_ taskID: String, exit: Int32) {
        guard let run = running, run.taskID == taskID else { return }
        running = nil
        ProcessInfo.processInfo.endActivity(run.activity)
        var task = threads[run.threadID]?.event("\(taskID)-task") ?? LinkEvent(id: "\(taskID)-task", kind: "task", taskID: taskID)
        task.endedAt = LinkClock.nowMs()
        task.at = task.endedAt ?? task.at
        if run.process.wasStopped {
            task.status = "stopped"
            task.summary = "Stopped"
        } else if let error = run.finalError {
            task.status = "failed"
            task.error = error
        } else if run.finalResult != nil || exit == 0 {
            task.status = "done"
            task.summary = run.finalResult.map { StepDescriber.trim($0, 300) }
        } else {
            task.status = "failed"
            task.error = Self.plannerFailure(run.process.errorText, exit: exit)
        }
        // Steps still running, and text still streaming, ended with the task.
        for event in threads[run.threadID]?.events ?? [] where event.taskID == taskID {
            if event.kind == "step", event.status == "running" {
                var ended = event
                ended.status = "failed"
                ended.error = task.status == "stopped" ? "Stopped" : "Didn't finish"
                emit(ended, in: run.threadID)
            } else if event.kind == "assistant", event.streaming == true {
                var ended = event
                ended.streaming = false
                emit(ended, in: run.threadID)
            }
        }
        // An approval nobody answered can't approve anything now.
        let unanswered = shownApprovals.filter { $0.value.threadID == run.threadID }.map(\.key)
        Task { [host] in for id in unanswered { await host.approvals.cancel(id: id) } }
        emit(task, in: run.threadID)
        threads[run.threadID]?.status = task.status == "failed" ? "failed" : "idle"
        save(run.threadID)
        broadcastStatusIfChanged()
    }

    // MARK: Approvals

    private func watchApprovals() async {
        let pending = await host.approvals.pending()
        let pendingIDs = Set(pending.map(\.id))
        if let run = running {
            for request in pending where shownApprovals[request.id] == nil && request.taskID == nil {
                let eventID = "\(run.taskID)-approval-\(request.id)"
                shownApprovals[request.id] = (run.threadID, eventID)
                let event = await approvalEvent(request, eventID: eventID, taskID: run.taskID)
                emit(event, in: run.threadID)
            }
        }
        for (id, place) in shownApprovals where !pendingIDs.contains(id) {
            shownApprovals[id] = nil
            guard var event = threads[place.threadID]?.event(place.eventID) else { continue }
            switch await host.approvals.decision(for: id) {
            case .approved: event.status = "approved"
            case .denied: event.status = "denied"
            default: event.status = "expired"
            }
            event.at = LinkClock.nowMs()
            emit(event, in: place.threadID)
        }
    }

    private func approvalEvent(_ request: ApprovalRequest, eventID: String, taskID: String) async -> LinkEvent {
        let subject = request.subject
        let pid = subject?.pid
        let found = pid.flatMap { RunningApps.info($0) }
        let appName = subject?.appName ?? found?.name
        let windowID = WindowFrames.window(pid: pid, windowID: subject?.windowID)
        let windowTitle = windowID.flatMap { WindowServer.window($0)?.title }
        let risks = request.risks.map(\.rawValue)
        var event = LinkEvent(id: eventID, kind: "approval", taskID: taskID)
        event.approvalID = request.id
        event.risks = risks
        event.title = ApprovalText.title(risks: risks, app: appName)
        event.detail = ApprovalText.detail(subject: subject, op: request.op, windowTitle: windowTitle)
        event.app = appName.map { LinkApp(name: $0, bundleID: subject?.bundleID ?? found?.bundleID, pid: pid) }
        event.windowID = windowID
        event.status = "pending"
        event.expiresAt = request.expiresAtMs
        if let windowID, let frame = await WindowFrames.capture(windowID: windowID, maxSide: 480, quality: 0.5) {
            event.image = frame.jpeg.base64EncodedString()
        }
        return event
    }

    private func respond(_ id: String, approve: Bool, device: PairedDevice) async throws {
        guard let request = await host.approvals.get(id), await host.approvals.decision(for: id) == nil else {
            throw LinkError.notFound("This was already answered, or it expired.")
        }
        let caller = Caller(.remote, name: "phone:\(device.name)")
        do {
            if let taskID = request.taskID {
                _ = try await host.tasks.respond(taskID, .approval(approve: approve, actionHash: approve ? request.actionHash : nil, signature: nil),
                                                 from: caller)
            } else if approve {
                try await host.approvals.approve(id: id, actionHash: request.actionHash)
            } else {
                try await host.approvals.deny(id: id)
            }
        } catch {
            throw LinkError.notFound("This was already answered, or it expired.")
        }
        await watchApprovals()
    }

    // MARK: Live view

    private func sendLiveFrame() async {
        guard let run = running, let target = run.liveTarget, server.hasWatchers,
              let windowID = WindowFrames.window(pid: target.pid, windowID: target.windowID) else { return }
        guard let frame = await WindowFrames.capture(windowID: windowID, maxSide: 900, quality: 0.6) else {
            if !PermissionsReport.current().screenRecording, running?.toldScreenRecording == false {
                running?.toldScreenRecording = true
                emit(.notice("\(run.taskID)-screen", "info",
                             "To show the Mac's window live, give Aero Screen Recording permission on the Mac: System Settings › Privacy & Security › Screen & System Audio Recording.",
                             taskID: run.taskID, settingsPane: "screen_recording"), in: run.threadID)
            }
            return
        }
        let fingerprint = frame.jpeg.hashValue
        guard running?.taskID == run.taskID, running?.lastFrame != fingerprint else { return }
        running?.lastFrame = fingerprint
        running?.frameSeq += 1
        let app = target.pid.flatMap { RunningApps.info($0)?.name } ?? ""
        server.sendFrame([
            "type": "frame", "task_id": run.taskID, "app": app, "window": frame.title, "width": frame.width, "height": frame.height,
            "format": "jpeg", "data": frame.jpeg.base64EncodedString(), "seq": running?.frameSeq ?? 0, "at": LinkClock.nowMs(),
        ])
    }

    // MARK: Threads

    private func emit(_ event: LinkEvent, in threadID: String) {
        guard var thread = threads[threadID] else { return }
        let stored = thread.upsert(event)
        threads[threadID] = thread
        server.broadcast(["type": "event", "thread_id": threadID, "event": LinkWire.object(stored)])
        if !(event.kind == "assistant" && event.streaming == true) { scheduleSave(threadID) }
    }

    private func scheduleSave(_ id: String) {
        guard pendingSaves.insert(id).inserted else { return }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self.save(id)
        }
    }

    private func save(_ id: String) {
        pendingSaves.remove(id)
        guard let thread = threads[id] else { return }
        try? writePrivately(thread, to: threadURL(id))
    }

    private func threadURL(_ id: String) -> URL {
        threadsDirectory.appendingPathComponent("\(id.replacingOccurrences(of: "/", with: "_")).json")
    }

    static func loadThreads(_ directory: URL) -> [String: LinkThread] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var loaded: [LinkThread] = files.filter { $0.pathExtension == "json" }.compactMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(LinkThread.self, from: $0) }
        }
        loaded.sort { $0.updatedAt > $1.updatedAt }
        var threads: [String: LinkThread] = [:]
        for var thread in loaded.prefix(200) {
            // Aero quit while it ran.
            if thread.status == "running" { thread.status = "failed" }
            threads[thread.id] = thread
        }
        return threads
    }

    static func title(for text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 60 ? String(line.prefix(59)) + "…" : line
    }

    static func errorText(_ output: String, _ parsed: JSONValue?) -> String {
        let message = parsed?["error"]?["message"]?.stringValue ?? parsed?["message"]?.stringValue ?? parsed?["error"]?.stringValue ?? output
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Error: ", "MCP error -32000: ", "MCP error -32603: "] where text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        return StepDescriber.trim(text, 200)
    }

    static func plannerFailure(_ stderr: String, exit: Int32) -> String {
        let lowered = stderr.lowercased()
        if lowered.contains("/login") || lowered.contains("not logged in") || lowered.contains("invalid api key") || lowered.contains("oauth") {
            return "Claude Code on your Mac isn't signed in. Run claude in Terminal on the Mac and type /login."
        }
        if lowered.contains("rate limit") || lowered.contains("usage limit") {
            return "Your Claude plan's usage limit was reached. Try again later."
        }
        if let line = stderr.split(whereSeparator: \.isNewline).last.map(String.init), !line.isEmpty { return StepDescriber.trim(line, 200) }
        return "Claude Code stopped unexpectedly (exit \(exit))."
    }

    static func macID(in directory: URL) -> String {
        let url = directory.appendingPathComponent("mac-id")
        if let id = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? id.write(to: url, atomically: true, encoding: .utf8)
        return id
    }

    static func screenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true
    }
}
