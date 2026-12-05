import HenchBrowser
import CoreGraphics
import CryptoKit
import Foundation
import HostEngine
import HostKit
import MacSystem

/// Hench Link's center: answers paired phones, holds the conversation (the main thread and side threads), answers each
/// message with a task of Claude's (through Claude Code or the Claude API, acting with Hench SDK), relays approvals both ways, and sends
/// the live view of the window being worked in.
public actor LinkCoordinator: LinkServerDelegate {
    public nonisolated let server: LinkServer
    public nonisolated let pairing: PairingStore
    /// What Hench asks of the person's iPhone (timers, where it is, opening a link): which phone, and its answers.
    public nonisolated let phone: PhoneActions
    /// Signing in to sites from the person's iPhone (`request_sign_in`); nil when there's no browser to sign in to.
    public nonisolated let signIns: SignInRelay?
    private let host: ActionHost
    private let threadsDirectory: URL
    /// Hench's version, as `status` gives it.
    let version: String
    private let harness: PlannerHarness
    private let home: HenchHome
    private var photos: LinkPhotos { LinkPhotos(folder: home.photos) }

    private var threads: [String: LinkThread] = [:]
    private var running: RunningTask?
    private var planner: LinkPlannerStatus
    private var lastStatus: LinkStatus?
    /// Approvals shown on phones: where each one's event lives.
    private var shownApprovals: [String: (threadID: String, eventID: String)] = [:]
    private var pendingSaves: Set<String> = []
    private var loops: [Task<Void, Never>] = []
    /// Told of every change phones should see, in order: Hench Cloud mirrors them into iCloud.
    private var observer: (@Sendable (LinkChange) -> Void)?
    /// Hench's own window on this Mac, in this process: told of the same changes, each until it stops watching.
    private var watchers: [UUID: AsyncStream<LinkChange>.Continuation] = [:]
    /// Phones watching the live view through iCloud (`icloud:<device id>`), each until its watch expires.
    private var cloudWatchers: [String: Date] = [:]
    /// Hench's own turns (texting first), each waiting for its end, by task id; and those stopped for taking too long.
    private var proactiveWaits: [String: CheckedContinuation<ProactiveTurnEnd, Never>] = [:]
    private var proactiveTimedOut: Set<String> = []
    /// The person's turns started since launch, so the proactive engine can tell Hench was busy between two looks.
    private var turnsStarted = 0
    /// Whether their computer's screen is locked: each turn says so, and work that needs it waits for an unlock.
    private let screen: ScreenLockSource
    /// When the screen last unlocked, and how long after that work waiting for it starts (apps' windows come back).
    private var unlockedAt: Date?
    let unlockSettle: TimeInterval
    /// Work waiting for an unlock longer than this is let go.
    static let longestUnlockWait: TimeInterval = 24 * 60 * 60
    /// Keeps the computer awake: plugged in, always (unless turned off); on battery, while a task runs.
    private let stayAwake: StayAwake?
    /// What's going on on their Mac, kept current (the app's; nil in tests): each message carries it.
    private let context: ContextKeeper?
    /// A picture of the page in Hench's browser, for the live view while the work is there.
    private let browserPicture: BrowserPicture?
    /// What Hench texts, once, when work has to wait for their computer to be unlocked.
    static let waitingText = "Your computer's locked, so I'll do this as soon as it's unlocked."
    /// Sign-in requests shown on phones, by id: where each one's card lives, and the step that asked for it.
    private var shownSignIns: [String: ShownSignIn] = [:]

    struct ShownSignIn {
        var threadID: String
        var eventID: String
        var taskID: String
        var stepID: String?
        var request: SignInRequest
    }

    /// How long a `live.watch` through iCloud lasts; the phone renews it while the picture is on screen.
    static let cloudWatchLifetime: TimeInterval = 45
    /// The least time between two pictures written to iCloud.
    static let cloudFrameInterval: TimeInterval = 3
    /// What a phone's device id is prefixed with when its requests come through iCloud.
    public static let cloudDevicePrefix = "icloud:"

    struct RunningTask {
        let taskID: String
        let threadID: String
        let run: PlannerRun
        let startedAt: Int64
        var describer: StepDescriber
        var steps: [String: (eventID: String, tool: String, input: JSONValue, started: Date)] = [:]
        var lastStep: (eventID: String, foldKey: String?)?
        var stepCount = 0
        var texts: [String: String] = [:]
        /// Tool calls on Hench's own memory and files: kept out of the steps. The value says whether it writes.
        var memoryCalls: [String: Bool] = [:]
        var liveTarget: (pid: Int32?, windowID: UInt32?)?
        /// The work is in Hench's own browser: the live view shows its page.
        var liveBrowser = false
        var lastFrame: Int?
        var frameSeq = 0
        /// The last picture given to phones watching through iCloud, and when.
        var lastCloudFrame: Int?
        var lastCloudFrameAt: Date?
        var toldScreenRecording = false
        /// Whether the Mac's state (Accessibility) was checked for this task's work.
        var checkedTheMac = false
        /// `wait_for_unlock` calls in flight, by call id: what's left to do.
        var unlockCalls: [String: String] = [:]
        /// show_card calls under way: the card each will show once it's checked.
        var cardCalls: [String: JSONValue] = [:]
        var cardsShown = 0
        /// What's left to do once the screen is unlocked, when the planner asked to wait for it.
        var waitsForUnlock: String?
        /// Calls refused at once because the screen is locked: kept out of the steps.
        var lockedCalls: Set<String> = []
        /// This turn picks up work that waited for an unlock: the person was told already.
        var resumed = false
        /// Keeps the Mac from idle sleep while the task runs.
        let activity: NSObjectProtocol
    }

    /// `directory` keeps paired phones, threads and the planner's working folder; `home` is Hench's memory and files.
    /// The planner is the person's Claude Code (`plannerOverride`: an executable to use instead, for tests).
    public init(host: ActionHost, identity: LinkIdentity, directory: URL, henchExecutable: String, version: String,
                model: String = "claude-opus-5-5", apiKey: @escaping @Sendable () -> String? = { nil }, plannerOverride: String? = nil,
                home: HenchHome = HenchHome(), phone: PhoneActions = PhoneActions(), screen: ScreenLockSource? = nil,
                unlockSettle: TimeInterval = 2, stayAwake: StayAwake? = nil, browserPicture: BrowserPicture? = nil,
                signIns: SignInRelay? = nil, context: ContextKeeper? = nil) {
        let harness = ClaudeCodeHarness(henchExecutable: henchExecutable, model: model,
                                        workingDirectory: directory.appendingPathComponent("planner", isDirectory: true),
                                        apiKey: apiKey, override: plannerOverride)
        self.init(host: host, identity: identity, directory: directory, version: version, harness: harness, model: model, home: home,
                  phone: phone, screen: screen, unlockSettle: unlockSettle, stayAwake: stayAwake, browserPicture: browserPicture,
                  signIns: signIns, context: context)
    }

    /// `phone` is shared with the `iphone_*` operations, which the app registers before the link starts. `screen` is the
    /// host's unless given (tests); `unlockSettle` is how long after an unlock waiting work starts. `signIns` is shared
    /// with `request_sign_in`, registered only when it has a browser to fill (nil, or none to fill: no signing in).
    public init(host: ActionHost, identity: LinkIdentity, directory: URL, version: String, harness: PlannerHarness,
                model: String = "claude-opus-5-5", home: HenchHome = HenchHome(), phone: PhoneActions = PhoneActions(),
                screen: ScreenLockSource? = nil, unlockSettle: TimeInterval = 2, stayAwake: StayAwake? = nil,
                browserPicture: BrowserPicture? = nil, signIns: SignInRelay? = nil, context: ContextKeeper? = nil) {
        self.host = host
        self.context = context
        self.phone = phone
        self.screen = screen ?? host.screen
        self.unlockSettle = unlockSettle
        self.stayAwake = stayAwake
        self.browserPicture = browserPicture
        self.signIns = signIns?.offered == true ? signIns : nil
        self.version = version
        self.harness = harness
        self.home = home
        threadsDirectory = directory.appendingPathComponent("threads", isDirectory: true)
        pairing = PairingStore(directory: directory)
        server = LinkServer(identity: identity, pairing: pairing, macID: Self.macID(in: directory),
                            macName: Host.current().localizedName ?? "Mac")
        planner = LinkPlannerStatus(available: false, signedIn: false, model: model, detail: "Checking Claude Code on this computer…")
        threads = Self.loadThreads(threadsDirectory)
        if threads[LinkThread.mainID] == nil { threads[LinkThread.mainID] = .main() }
    }

    public func start() async {
        home.prepare()
        server.delegate = self
        server.start()
        await phone.attach(local: server)
        await signIns?.present { [weak self] request in await self?.showSignIn(request) ?? false }
        let lockChanges = screen.changes()
        loops = [
            repeating(every: 0.4) { await $0.watchApprovals() },
            repeating(every: 1.0 / 3.0) { await $0.sendLiveFrame() },
            repeating(every: 2) { await $0.broadcastStatusIfChanged() },
            repeating(every: 60) { await $0.refreshPlanner() },
            Task { [weak self] in
                for await locked in lockChanges { await self?.screenChanged(locked: locked) }
            },
        ]
    }

    public func stop() {
        loops.forEach { $0.cancel() }
        loops = []
        if let signIns { Task { await signIns.stopAll() } }
        running?.run.stop()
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
        components.scheme = "hench"
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "v", value: "\(LinkServer.protocolVersion)"),
            URLQueryItem(name: "id", value: server.macID),
            URLQueryItem(name: "n", value: server.macName),
            URLQueryItem(name: "h", value: LinkAddresses.current().joined(separator: ",")),
            URLQueryItem(name: "p", value: "\(port)"),
            URLQueryItem(name: "fp", value: server.identity.fingerprint),
            URLQueryItem(name: "c", value: code),
        ]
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

    // MARK: Through iCloud

    /// Starts telling `handler` of every change phones should see (events, thread summaries, status, pictures for
    /// phones watching through iCloud), in order, on this actor. There is one observer: Hench Cloud.
    public func observe(_ handler: @escaping @Sendable (LinkChange) -> Void) {
        observer = handler
    }

    /// A request from a phone through iCloud (a `Command` record), answered as one from a paired phone on the local
    /// network. `device` is the phone, with the id `icloud:<device id>`. Returns the result's `data`, or throws.
    public func handleCloud(_ type: String, _ body: JSONValue, device: PairedDevice) async throws -> JSONValue {
        guard type != "pair", type != "hello" else { throw LinkError.invalid("\(type) is only for the local network") }
        return try await handle(type, body, device: device, connection: nil)
    }

    /// Whether a phone watches the live view through iCloud at `now`.
    func cloudWatching(at now: Date = Date()) -> Bool {
        cloudWatchers.values.contains { $0 > now }
    }

    /// The phone's own device id, for a device that asks through iCloud; nil for one on the local network.
    static func cloudPhoneID(_ deviceID: String) -> String? {
        deviceID.hasPrefix(cloudDevicePrefix) ? String(deviceID.dropFirst(cloudDevicePrefix.count)) : nil
    }

    /// Every thread phones see, as it is now, for mirroring into iCloud.
    func allThreads() -> [LinkThread] {
        threads.values.filter { !$0.isHidden }
    }

    // MARK: On this Mac

    /// Who answers from Hench's own window: the person at this Mac.
    static let personHere = Caller(.local, name: "app:person")

    /// For Hench's own window on this Mac, in this process: every thread phones see as it is now, and the status, then
    /// every change after them, in order (pictures for phones watching through iCloud aside), until the stream ends.
    public func watch() -> (threads: [LinkThread], status: LinkStatus, changes: AsyncStream<LinkChange>) {
        let id = UUID()
        let (changes, continuation) = AsyncStream.makeStream(of: LinkChange.self)
        continuation.onTermination = { [weak self] _ in Task { await self?.unwatch(id) } }
        watchers[id] = continuation
        return (allThreads(), status(), changes)
    }

    private func unwatch(_ id: UUID) {
        watchers[id] = nil
    }

    /// Stops the person's running task, as `task.stop` does for a phone; a task waiting for their computer to be
    /// unlocked stops waiting.
    public func stopTask(_ taskID: String) throws {
        if let run = running, run.taskID == taskID, !runningHidden {
            // A sign-in it waits for ends now, not once the planner has stopped.
            if let signIns { Task { await signIns.stopAll() } }
            run.run.stop()
            return
        }
        guard let thread = threads.values.first(where: { $0.unlockWaits.contains { $0.taskID == taskID } }) else {
            throw LinkError.notFound("That task is not running.")
        }
        threads[thread.id]?.unlockWaits.removeAll { $0.taskID == taskID }
        endWaiting(taskID, in: thread.id, status: "stopped", error: nil)
    }

    /// Answers an approval from this Mac, as `approval.respond` does for a phone.
    public func answerApproval(_ approvalID: String, approve: Bool) async throws {
        try await respond(approvalID, approve: approve, caller: Self.personHere)
    }

    /// A picture of the window the person's running task works in, taken now; nil when nothing runs, it hasn't worked
    /// in a window yet, or the window can't be captured (no Screen Recording permission, closed).
    public func livePicture(maxSide: Int = 1200) async -> LinkFrame? {
        guard let run = running, !runningHidden else { return nil }
        if run.liveBrowser {
            guard let frame = await browserFrame(maxSide: maxSide, quality: 0.7) else { return nil }
            return LinkFrame(taskID: run.taskID, app: BrowserOperations.appName, window: frame.title, width: frame.width, height: frame.height,
                             seq: 0, at: LinkClock.nowMs(), jpeg: frame.jpeg)
        }
        guard let target = run.liveTarget,
              let windowID = WindowFrames.window(pid: target.pid, windowID: target.windowID),
              let frame = await WindowFrames.capture(windowID: windowID, maxSide: maxSide, quality: 0.7) else { return nil }
        let app = target.pid.flatMap { RunningApps.info($0)?.name } ?? ""
        return LinkFrame(taskID: run.taskID, app: app, window: frame.title, width: frame.width, height: frame.height, seq: 0,
                         at: LinkClock.nowMs(), jpeg: frame.jpeg)
    }

    /// Tells Hench Cloud and this Mac's own window of a change phones should see.
    private func tell(_ change: LinkChange) {
        observer?(change)
        for watcher in watchers.values { watcher.yield(change) }
    }

    /// Hench says something on its own, not in answer to a message (a reminder, something it noticed): an `assistant`
    /// event with no task, in the main thread unless another is given. Phones get it like any event, and through
    /// iCloud it also comes as a notification. The thread's planner hears of it with the thread's next turn, once.
    @discardableResult
    public func post(_ text: String, in threadID: String = LinkThread.mainID) throws -> LinkEvent {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LinkError.invalid("The message is empty.") }
        guard let thread = threads[threadID], !thread.isHidden else { throw LinkError.notFound("That conversation no longer exists.") }
        var event = LinkEvent(id: "hench-\(UUID().uuidString.lowercased())", kind: "assistant")
        event.text = trimmed
        event.streaming = false
        threads[threadID]?.ownMessages.append(LinkOwnMessage(text: trimmed, at: event.at))
        emit(event, in: threadID)
        return threads[threadID]?.event(event.id) ?? event
    }

    /// Hench starts work of its own in the main thread, as it would for a message of theirs: something they asked it
    /// to do later (a follow-up of kind task, a watch's next step). `announce` is posted first, as a message from Hench,
    /// so they see why it started; `request` is what the planner is told, and they don't see it. The work is ordinary
    /// work on the Mac: its steps show, and anything risky waits for their approval on the phone. Returns false, and
    /// starts nothing, unless Hench is free.
    @discardableResult
    public func startOwnWork(_ request: String, announce: String) throws -> Bool {
        guard running == nil, waitingMessages().isEmpty else { return false }
        if !planner.available { throw LinkError("planner_unavailable", planner.detail ?? "Claude isn't ready on your computer.") }
        try post(announce)
        return try startTask(in: LinkThread.mainID, request: request) != nil
    }

    // MARK: Hench's own turns

    /// Whether Hench is busy with the person (a turn of theirs running, or messages waiting), and how many of their
    /// turns have started since launch.
    public func activity() -> LinkActivity {
        LinkActivity(busy: (running != nil && !runningHidden) || !waitingMessages().isEmpty, turns: turnsStarted)
    }

    /// Runs one turn of Hench's own (texting first) in the hidden thread, with only `tools`, and waits for its end. It
    /// starts only when Hench is free; a message from the person stops it (`.interrupted`), and so does taking longer
    /// than `limit` (`.failed`). The phone never sees it: whoever asked posts what it came to, if anything. The request
    /// comes after the conversation with them since the last such turn, so Hench knows what they already talked about.
    public func proactiveTurn(_ request: String, tools: [String], limit: TimeInterval = 300) async -> ProactiveTurnEnd {
        guard running == nil, waitingMessages().isEmpty else { return .busy }
        let id = LinkThread.proactiveID
        if threads[id] == nil { threads[id] = .proactive() }
        // What an earlier turn left unanswered (Hench quit before it started), and all but the latest events, go.
        threads[id]?.events.removeAll { $0.kind == "user" && $0.taskID == nil }
        if let count = threads[id]?.events.count, count > 400 { threads[id]?.events.removeFirst(count - 400) }
        let message = LinkEvent.user([lately(), request].compactMap { $0 }.joined(separator: "\n\n"))
        emit(message, in: id)
        let taskID: String?
        do {
            taskID = try startTask(in: id, tools: tools)
        } catch {
            threads[id]?.events.removeAll { $0.id == message.id }
            return .failed((error as? LinkError)?.message ?? "\(error)")
        }
        guard let taskID else { return .busy }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            await self?.stopProactive(taskID)
        }
        return await withCheckedContinuation { proactiveWaits[taskID] = $0 }
    }

    private func stopProactive(_ taskID: String) {
        guard let run = running, run.taskID == taskID else { return }
        proactiveTimedOut.insert(taskID)
        run.run.stop()
    }

    /// The conversation in the main thread since Hench's last turn of its own, for the next: what they already know.
    private func lately() -> String? {
        let since = threads[LinkThread.proactiveID]?.events.last { $0.kind == "task" }?.startedAt ?? 0
        let said = (threads[LinkThread.mainID]?.events ?? []).filter {
            ($0.kind == "user" || $0.kind == "assistant") && $0.at > since && !($0.text ?? "").isEmpty && $0.streaming != true
        }.suffix(8)
        guard !said.isEmpty else { return nil }
        let lines = said.map { "\($0.kind == "user" ? "Them" : "You"): \(StepDescriber.trim($0.text ?? "", 400))" }
        return "[Your conversation with them since you last looked, newest last:\n\(lines.joined(separator: "\n"))]"
    }

    /// The person's messages waiting for their turn, oldest first, by thread.
    private func waitingMessages() -> [(threadID: String, at: Int64)] {
        threads.values.filter { !$0.isHidden }.compactMap { thread in
            thread.events.first { $0.kind == "user" && ($0.queued == true || $0.taskID == nil) }.map { (thread.id, $0.at) }
        }.sorted { $0.at < $1.at }
    }

    private var runningHidden: Bool {
        running.map { threads[$0.threadID]?.isHidden ?? false } ?? false
    }

    public nonisolated func linkServer(_ server: LinkServer, connected device: PairedDevice, connection: UUID) {
        Task { await self.greet(connection) }
        Task { await self.phone.heard(from: device.id) }
    }

    public nonisolated func linkServer(_ server: LinkServer, closed connection: UUID) {}

    private func greet(_ connection: UUID) {
        server.send(["type": "status", "status": LinkWire.object(status())], toConnection: connection)
    }

    /// One request from a phone. `connection` is its connection to the link server; nil when it came through iCloud.
    private func handle(_ type: String, _ body: JSONValue, device: PairedDevice, connection: UUID?) async throws -> JSONValue {
        // The phone texted from last, and reachable, is the one Hench's iPhone tools ask.
        await phone.heard(from: device.id, texted: type == "message.send" || type == "task.start")
        switch type {
        case "ping":
            return ["at": .number(Double(LinkClock.nowMs()))]
        case "status":
            return try JSONValue.encode(status())
        case "threads.list":
            let limit = max(1, min(body["limit"]?.intValue ?? 50, 200))
            let sides = threads.values.filter { !$0.isMain && !$0.isHidden }.sorted { $0.updatedAt > $1.updatedAt }
            let ordered = (threads[LinkThread.mainID].map { [$0] } ?? []) + sides
            return ["threads": try JSONValue.encode(Array(ordered.prefix(limit).map(\.summary)))]
        case "thread.get":
            let thread = try thread(body)
            return JSONValue(any: thread.wire)
        case "thread.branch":
            return try branch(body)
        case "thread.delete":
            let thread = try thread(body)
            guard !thread.isMain else { throw LinkError.invalid("The main conversation can't be deleted.") }
            if running?.threadID == thread.id { running?.run.stop() }
            threads[thread.id] = nil
            try? FileManager.default.removeItem(at: threadURL(thread.id))
            tell(.threadDeleted(thread.id))
            return [:]
        case "message.send", "task.start":
            // task.start: what phones before the conversation sent; it now means a message.
            let text = (body["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // Photos come first, each in its own image.upload; the message names them.
            let ids = (body["images"]?.arrayValue ?? []).compactMap(\.stringValue)
            guard ids.count <= LinkPhotos.mostPerMessage else { throw LinkError.invalid("Send up to \(LinkPhotos.mostPerMessage) photos at a time.") }
            let images = try ids.map { id in
                guard let image = photos.image(id) else { throw LinkError.invalid("A photo in that message didn't arrive. Send it again.") }
                return image
            }
            guard !text.isEmpty || !images.isEmpty else { throw LinkError.invalid("The message is empty.") }
            guard text.count <= 8000 else { throw LinkError.invalid("That message is too long.") }
            return try await send(text, images: images, threadID: body["thread_id"]?.stringValue ?? LinkThread.mainID)
        case "image.upload":
            let image = try photos.save(id: body["image_id"]?.stringValue ?? "", base64: body["data"]?.stringValue ?? "")
            return ["image_id": .string(image.id), "width": .number(Double(image.width)), "height": .number(Double(image.height))]
        case "image.get":
            guard let id = body["image_id"]?.stringValue, let data = photos.data(id) else {
                throw LinkError.notFound("That photo isn't on your computer any more.")
            }
            return ["image_id": .string(id.lowercased()), "data": .string(data.base64EncodedString())]
        case "tasks.list":
            let limit = max(1, min(body["limit"]?.intValue ?? 50, 200))
            let tasks = allThreads().flatMap(\.tasks).sorted { $0.startedAt > $1.startedAt }.prefix(limit)
            return ["tasks": try JSONValue.encode(Array(tasks))]
        case "task.stop":
            try stopTask(body["task_id"]?.stringValue ?? "")
            return [:]
        case "approval.respond":
            guard let id = body["approval_id"]?.stringValue, let decision = body["decision"]?.stringValue,
                  decision == "approve" || decision == "deny" else {
                throw LinkError.invalid("approval.respond needs approval_id and a decision of approve or deny")
            }
            try await respond(id, approve: decision == "approve", caller: Caller(.remote, name: "phone:\(device.name)"))
            return [:]
        case "sign_in.respond", "sign_in.cancel":
            // What the person sent to sign in: handed to the browser and forgotten, never kept or shown.
            guard let signIns else { throw LinkError.notFound("Hench isn't waiting for you to sign in.") }
            guard let id = body["sign_in_id"]?.stringValue, !id.isEmpty else { throw LinkError.invalid("\(type) needs sign_in_id") }
            if type == "sign_in.cancel" {
                try await signIns.cancel(id)
            } else {
                guard let attempt = body["attempt"]?.intValue else { throw LinkError.invalid("sign_in.respond needs attempt") }
                try await signIns.answer(id, attempt: attempt, values: SignInValues(
                    username: body["username"]?.stringValue, password: body["password"]?.stringValue, code: body["code"]?.stringValue))
            }
            return [:]
        case "live.watch":
            if let connection {
                server.setWatching(connection, true)
                running?.lastFrame = nil
            } else {
                // Through iCloud a watch lasts a while, and the phone renews it; the first picture goes at once.
                cloudWatchers[device.id] = Date().addingTimeInterval(Self.cloudWatchLifetime)
                running?.lastCloudFrame = nil
                running?.lastCloudFrameAt = nil
            }
            return [:]
        case "live.unwatch":
            if let connection { server.setWatching(connection, false) } else { cloudWatchers[device.id] = nil }
            return [:]
        case "device.unpair":
            // The phone is forgetting this Mac: forget it here too, so it leaves the Mac's list of paired iPhones and
            // its token stops working. The connection closes once this answer has had time to reach it. Through
            // iCloud, it is the local-network credential `device.link` gave the phone that is forgotten.
            let phoneID = Self.cloudPhoneID(device.id) ?? device.id
            cloudWatchers[device.id] = nil
            pairing.revoke(phoneID)
            let server = server
            Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                server.disconnect(deviceID: phoneID)
            }
            return [:]
        case "action.result":
            // A phone's answer to something Hench asked of it (docs/hench-device.md).
            guard await phone.answer(body, from: device.id) else {
                throw LinkError.notFound("Hench is no longer waiting for that.")
            }
            return [:]
        case "device.link":
            // Through iCloud only: the Apple ID is the pairing, so the phone gets a local-network credential without
            // scanning a code, and connects straight to the Mac when they share a network.
            guard connection == nil, let phoneID = Self.cloudPhoneID(device.id) else { throw LinkError.invalid("Unknown request \(type)") }
            guard let port = server.port else {
                throw LinkError("internal", "Hench isn't listening on this computer's network yet. Try again in a moment.")
            }
            let given = body["device"]?.objectValue ?? [:]
            let info: [String: Any] = [
                "name": given["name"]?.stringValue ?? device.name, "model": given["model"]?.stringValue ?? device.model,
                "os": given["os"]?.stringValue ?? device.os, "app_version": given["app_version"]?.stringValue ?? device.appVersion,
            ]
            let (_, token) = try pairing.link(deviceID: phoneID, device: info)
            return ["device_id": .string(phoneID), "token": .string(token), "fingerprint": .string(server.identity.fingerprint),
                    "hosts": .array(LinkAddresses.current().map(JSONValue.string)), "port": .number(Double(port))]
        default:
            throw LinkError.invalid("Unknown request \(type)")
        }
    }

    private func thread(_ body: JSONValue) throws -> LinkThread {
        guard let id = body["thread_id"]?.stringValue, let thread = threads[id], !thread.isHidden else {
            throw LinkError.notFound("That conversation no longer exists.")
        }
        return thread
    }

    // MARK: Status

    func status() -> LinkStatus {
        let permissions = PermissionsReport.current()
        // A turn of Hench's own is not shown: the person's next message stops it.
        let shown = runningHidden ? nil : running
        return LinkStatus(
            mac: .init(id: server.macID, name: server.macName), version: version,
            permissions: .init(accessibility: permissions.accessibility, screenRecording: permissions.screenRecording,
                               inputMonitoring: permissions.inputMonitoring),
            planner: planner, busy: shown != nil,
            runningTask: shown.map { .init(taskID: $0.taskID, threadID: $0.threadID) },
            queued: threads.values.reduce(0) { $0 + $1.events.filter { $0.queued == true }.count }
        )
    }

    private func broadcastStatusIfChanged() {
        let current = status()
        guard current != lastStatus else { return }
        lastStatus = current
        server.broadcast(["type": "status", "status": LinkWire.object(current)])
        tell(.status(current))
    }

    /// Checks the planner (for Claude Code: installed and signed in).
    func refreshPlanner() async {
        planner = await harness.check()
        // Messages that waited for the planner (or for Hench to start again) are answered now.
        if planner.available { startNext() }
    }

    // MARK: Tasks

    /// Adds the user's message to the thread, and answers it now if Hench is free. While Hench works in this thread,
    /// it goes to the running turn; while it works elsewhere, it waits its turn.
    private func send(_ text: String, images: [LinkImage] = [], threadID: String) async throws -> JSONValue {
        guard let thread = threads[threadID], !thread.isHidden else { throw LinkError.notFound("That conversation no longer exists.") }
        if !planner.available { await refreshPlanner() }
        guard planner.available else {
            throw LinkError("planner_unavailable", planner.detail ?? "Hench can't think right now: Claude isn't ready on your computer.")
        }
        var message = LinkEvent.user(text)
        if !images.isEmpty { message.images = images }
        if let run = running, runningHidden {
            // The person comes first: Hench's own turn stops (it is tried again later), and theirs starts once it has.
            run.run.stop()
            emit(message, in: threadID)
            return ["thread_id": .string(threadID), "event_id": .string(message.id)]
        }
        if let run = running, run.threadID == threadID, run.run.steer(plannerText(message), photos: photoFiles([message])) {
            // Hench is working in this conversation: the message reaches it between steps, so they can add to,
            // change or stop what it's doing, instead of waiting for it to finish.
            message.taskID = run.taskID
            emit(message, in: threadID)
            return ["thread_id": .string(threadID), "event_id": .string(message.id), "task_id": .string(run.taskID)]
        }
        if running != nil {
            message.queued = true
            emit(message, in: threadID)
            broadcastStatusIfChanged()
            return ["thread_id": .string(threadID), "event_id": .string(message.id)]
        }
        emit(message, in: threadID)
        do {
            let taskID = try startTask(in: threadID)
            return ["thread_id": .string(threadID), "event_id": .string(message.id), "task_id": taskID.map(JSONValue.string) ?? .null]
        } catch {
            // It could not start: the message waits, and is answered once the planner can run.
            message.queued = true
            emit(message, in: threadID)
            throw error
        }
    }

    /// A message of theirs as the planner reads it: its words, and where each photo with it is saved (Claude sees the
    /// photos themselves too; the paths let its tools use the files).
    private func plannerText(_ message: LinkEvent) -> String {
        let notes = (message.images ?? []).map { "[A photo they sent, saved at \(photos.url($0.id).path)]" }
        return ([message.text ?? ""] + notes).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The saved photos of these messages, in order.
    private func photoFiles(_ messages: [LinkEvent]) -> [URL] {
        messages.flatMap { $0.images ?? [] }.map { photos.url($0.id) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Starts the oldest waiting message's thread, if Hench is free; with none, work that waited for their computer to
    /// be unlocked, once it is.
    private func startNext() {
        guard running == nil else { return }
        expireUnlockWaits()
        let next: (threadID: String, wait: LinkUnlockWait?)
        if let message = waitingMessages().first {
            next = (message.threadID, nil)
        } else if let wait = nextUnlockWait() {
            next = (wait.threadID, wait.wait)
        } else {
            return
        }
        do {
            _ = try startTask(in: next.threadID, resuming: next.wait)
        } catch {
            // The planner can't run: the messages (and the work) stay waiting, and the phone sees why in the status.
            planner = LinkPlannerStatus(available: false, signedIn: planner.signedIn, model: planner.model,
                                        detail: (error as? LinkError)?.message ?? "\(error)")
            broadcastStatusIfChanged()
        }
    }

    // MARK: Waiting for an unlock

    /// The oldest work waiting for an unlock, once the screen is unlocked and has been for `unlockSettle`.
    private func nextUnlockWait(now: Date = Date()) -> (threadID: String, wait: LinkUnlockWait)? {
        guard !screen.isLocked else { return nil }
        if let unlockedAt, now.timeIntervalSince(unlockedAt) < unlockSettle { return nil }
        return threads.values.filter { !$0.isHidden }
            .flatMap { thread in thread.unlockWaits.map { (threadID: thread.id, wait: $0) } }
            .min { $0.wait.since < $1.wait.since }
    }

    /// The screen locked or unlocked. Once unlocked (and settled), work that waited for it starts.
    private func screenChanged(locked: Bool) async {
        guard !locked else { return }
        unlockedAt = Date()
        guard threads.values.contains(where: { !$0.unlockWaits.isEmpty }) else { return }
        if unlockSettle > 0 { try? await Task.sleep(nanoseconds: UInt64(unlockSettle * 1_000_000_000)) }
        startNext()
    }

    /// Lets go of work that waited longer than `longestUnlockWait`: their computer stayed locked.
    func expireUnlockWaits(now: Date = Date()) {
        let oldest = Int64((now.timeIntervalSince1970 - Self.longestUnlockWait) * 1000)
        for thread in threads.values {
            for wait in thread.unlockWaits where wait.since < oldest {
                threads[thread.id]?.unlockWaits.removeAll { $0.taskID == wait.taskID }
                endWaiting(wait.taskID, in: thread.id, status: "failed", error: "Your computer stayed locked for a day, so I let this go.")
            }
        }
    }

    /// Ends a task that was waiting for an unlock: stopped from the phone, or let go.
    private func endWaiting(_ taskID: String, in threadID: String, status: String, error: String?) {
        var task = threads[threadID]?.event("\(taskID)-task") ?? LinkEvent(id: "\(taskID)-task", kind: "task", taskID: taskID)
        task.status = status
        task.summary = status == "stopped" ? "Stopped" : nil
        task.error = error
        task.endedAt = LinkClock.nowMs()
        task.at = task.endedAt ?? task.at
        emit(task, in: threadID)
        save(threadID)
        broadcastStatusIfChanged()
    }

    /// Answers the thread's unanswered messages (the one just sent, or all those waiting) in one task, or picks up work
    /// that waited for an unlock (`resuming`), as the same task. Returns its id. `tools` narrows the planner's tools
    /// (Hench's own turns).
    private func startTask(in threadID: String, tools: [String]? = nil, resuming wait: LinkUnlockWait? = nil,
                           request: String? = nil) throws -> String? {
        guard running == nil, var thread = threads[threadID] else { return nil }
        let messages = wait != nil ? [] : thread.events.filter { $0.kind == "user" && ($0.queued == true || $0.taskID == nil) }
        guard !messages.isEmpty || wait != nil || request != nil else { return nil }
        let taskID = wait?.taskID ?? UUID().uuidString.lowercased()
        let resume = thread.plannerSession != nil
        let session = thread.plannerSession ?? UUID().uuidString.lowercased()
        // The instructions stay the same from turn to turn (so the conversation stays cached); what changes (the
        // time, whether their computer is locked, the memory, what Hench texted them on its own) comes with the message.
        let memory = home.briefing()
        let digest = SHA256.hash(data: Data(memory.utf8)).map { String(format: "%02x", $0) }.joined()
        let sendMemory = !resume || thread.memoryDigest != digest || thread.turnsSinceMemory >= 20
        var parts = [HenchInstructions.turnContext(memory: sendMemory ? memory : nil, ownMessages: thread.ownMessages,
                                                  screenLocked: screen.isLocked,
                                                  browser: HenchInstructions.browser(WebBrowserChoice.current(), theirs: DefaultBrowser.current()))]
        // What's going on on their Mac, and what changed there since the planner last heard.
        let situationAt = Date()
        if let block = context?.situation(since: thread.contextSeenAt.map(Date.init(timeIntervalSince1970:)), screenLocked: screen.isLocked,
                                          now: situationAt) {
            parts.append(block)
        }
        if let context = branchContext(thread) { parts.append(context) }
        if let wait { parts.append(HenchInstructions.unlocked(wait.task)) }
        if let request { parts.append(request) }
        if !messages.isEmpty { parts.append(messages.map(plannerText).joined(separator: "\n\n")) }
        let instructions = HenchInstructions.make(macName: server.macName, home: home, signIn: signIns != nil)
        let run = try harness.start(parts.joined(separator: "\n\n"), photos: photoFiles(messages), instructions: instructions,
                                    session: session, resume: resume, tools: tools)
        thread.plannerSession = session
        thread.ownMessages = []
        if context != nil { thread.contextSeenAt = situationAt.timeIntervalSince1970 }
        if let wait { thread.unlockWaits.removeAll { $0.taskID == wait.taskID } }
        if !thread.isHidden { turnsStarted += 1 }
        if sendMemory {
            thread.memoryDigest = digest
            thread.turnsSinceMemory = 0
        } else {
            thread.turnsSinceMemory += 1
        }
        thread.status = "running"
        threads[thread.id] = thread
        let now = LinkClock.nowMs()
        // The person is away from the Mac: it must not fall asleep halfway through (with `stayAwake`, its assertion
        // sees to that, on battery too; the activity still keeps App Nap away).
        stayAwake?.setWorking(true)
        let activity = ProcessInfo.processInfo.beginActivity(options: stayAwake == nil ? [.userInitiated, .idleSystemSleepDisabled]
                                                                 : .userInitiatedAllowingIdleSystemSleep,
                                                             reason: thread.isHidden ? "Hench is deciding whether to text you"
                                                                 : "Answering a message from Hench on iPhone")
        running = RunningTask(taskID: taskID, threadID: thread.id, run: run, startedAt: now,
                              describer: StepDescriber(lookUpApp: { pid in RunningApps.info(pid).map { ($0.name, $0.bundleID) } }),
                              activity: activity)
        running?.resumed = wait != nil
        for var message in messages {
            message.queued = nil
            message.taskID = taskID
            emit(message, in: thread.id)
        }
        var task = LinkEvent(id: "\(taskID)-task", kind: "task", taskID: taskID)
        task.status = "running"
        task.startedAt = now
        emit(task, in: thread.id)
        save(thread.id)
        broadcastStatusIfChanged()
        Task { await self.pump(run, taskID: taskID) }
        return taskID
    }

    /// For a side thread's first message: what it branched from, and the conversation just before.
    private func branchContext(_ thread: LinkThread) -> String? {
        guard !thread.isMain, thread.plannerSession == nil, let branch = thread.events.first(where: { $0.kind == "branch" }) else { return nil }
        var earlier: [String] = []
        if let parent = thread.parent, let source = threads[parent.threadID],
           let index = source.events.firstIndex(where: { $0.id == parent.eventID }) {
            earlier = source.events[..<index].filter { ($0.kind == "user" || $0.kind == "assistant") && !($0.text ?? "").isEmpty }.suffix(8)
                .map { "\($0.kind == "user" ? "Them" : "You"): \(StepDescriber.trim($0.text ?? "", 600))" }
        }
        return """
        [This is a side thread. They started it from one message of your conversation, to follow that up on its own.\
        \(earlier.isEmpty ? "" : "\nThe conversation just before it:\n" + earlier.joined(separator: "\n"))
        The message they started it from (\(branch.role == "user" ? "theirs" : "yours")):
        \(StepDescriber.trim(branch.text ?? "", 2000))
        Their first message in the side thread follows.]
        """
    }

    /// A new side thread, starting from one message of a thread.
    private func branch(_ body: JSONValue) throws -> JSONValue {
        let source = try thread(body)
        guard let eventID = body["event_id"]?.stringValue, let event = source.event(eventID),
              event.kind == "user" || event.kind == "assistant" || event.kind == "branch", let text = event.text, !text.isEmpty else {
            throw LinkError.notFound("That message no longer exists.")
        }
        let origin = LinkEventRef(threadID: source.id, eventID: eventID)
        var side = LinkThread(title: LinkThread.trimmedTitle(text), kind: "side", parent: origin)
        threads[side.id] = side
        var start = LinkEvent(id: "branch", kind: "branch")
        start.from = origin
        start.role = event.kind == "branch" ? event.role : event.kind
        start.text = text
        emit(start, in: side.id)
        side = threads[side.id] ?? side
        save(side.id)
        return ["thread": try JSONValue.encode(side.summary)]
    }

    /// Tools whose work needs the Mac's windows: before the first of a task, check what would keep it from working.
    static let windowTools: Set<String> = ["act", "click_at", "drag", "observe", "press", "read_text", "screenshot", "scroll_at", "type_text",
                                           "windows", "wait", "settle", "release"]

    /// Tells the phone what will keep Hench from working on the Mac, before it fails on it.
    private func warnAboutTheMac(taskID: String, threadID: String) {
        let permissions = PermissionsReport.current()
        if !permissions.accessibility {
            emit(.notice("\(taskID)-accessibility", "warning",
                         "Hench can't use apps on your computer until it has Accessibility permission. On the computer: System Settings › Privacy & Security › Accessibility › Hench.",
                         taskID: taskID, settingsPane: "accessibility"), in: threadID)
        }
    }

    private func pump(_ run: PlannerRun, taskID: String) async {
        for await update in run.updates { await apply(update, taskID: taskID) }
        let failure = await run.ended()
        finish(taskID, failure: failure)
    }

    private func apply(_ update: PlannerUpdate, taskID: String) async {
        guard var run = running, run.taskID == taskID else { return }
        defer { if running?.taskID == taskID { running = run } }
        switch update {
        case .started(let henchConnected):
            if !henchConnected {
                emit(.notice("\(taskID)-sdk", "error", "Hench couldn't reach its tools on your computer, so it can't use it this time. Quit Hench there, open it again, and try again.",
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
            let name = StepDescriber.bareName(tool)
            if name == CardOperation.name {
                // Not work on the Mac: a card in the conversation, once the operation has checked it.
                if let card = try? LinkCard.make(input) { run.cardCalls[id] = card }
                return
            }
            if name == UnlockOperation.name {
                // Not work on the Mac: the text and the wait come when the turn ends.
                run.unlockCalls[id] = (input["task"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return
            }
            if screen.isLocked, host.operations.operation(named: name)?.spec.needsScreen == true {
                // Refused at once while the screen is locked: no step for the person to see fail.
                run.lockedCalls.insert(id)
                return
            }
            if let writes = memoryCall(tool, input) {
                // Hench's own notes: not work on the Mac. A write shows as a quiet line; a read shows nothing.
                run.memoryCalls[id] = writes
                if writes {
                    var event = LinkEvent(id: "\(taskID)-memory-\(id)", kind: "memory", taskID: taskID)
                    event.tool = StepDescriber.bareName(tool)
                    event.title = "Memory updated"
                    event.detail = input["path"]?.stringValue.map { ($0 as NSString).lastPathComponent }
                    event.status = "running"
                    emit(event, in: run.threadID)
                }
                return
            }
            if !run.checkedTheMac, Self.windowTools.contains(StepDescriber.bareName(tool)) {
                run.checkedTheMac = true
                warnAboutTheMac(taskID: taskID, threadID: run.threadID)
            }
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
            if event.tool == SignInOperation.name,
               let (requestID, shown) = shownSignIns.first(where: { $0.value.taskID == taskID && $0.value.stepID == nil }) {
                // The card is on the phone already: the step names the site.
                shownSignIns[requestID]?.stepID = eventID
                event.title = Self.signInStepTitle(shown.request)
            }
            event.detail = step.detail
            event.app = step.app
            event.windowID = step.windowID
            event.status = "running"
            emit(event, in: run.threadID)
            if BrowserOperations.names.contains(name) {
                run.liveBrowser = true
            } else if let window = run.describer.window(of: input, output: nil) {
                run.liveTarget = window
                run.liveBrowser = false
            }
        case .toolFinished(let id, let output, let isError):
            if let card = run.cardCalls.removeValue(forKey: id) {
                guard !isError, run.cardsShown < LinkCard.mostPerTurn else { return }
                run.cardsShown += 1
                var event = LinkEvent(id: "\(taskID)-card-\(id)", kind: "card", taskID: taskID)
                event.card = card
                event.text = LinkCard.summary(card)
                emit(event, in: run.threadID)
                return
            }
            if let task = run.unlockCalls.removeValue(forKey: id) {
                // Asked twice in a turn for different things: both wait.
                if !isError, !task.isEmpty, run.waitsForUnlock != task {
                    run.waitsForUnlock = [run.waitsForUnlock, task].compactMap { $0 }.joined(separator: "\n")
                }
                return
            }
            if run.lockedCalls.remove(id) != nil { return }
            if let writes = run.memoryCalls.removeValue(forKey: id) {
                guard writes, var event = threads[run.threadID]?.event("\(taskID)-memory-\(id)") else { return }
                event.status = isError ? "failed" : "done"
                event.at = LinkClock.nowMs()
                emit(event, in: run.threadID)
                return
            }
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
        case .finished:
            break
        }
    }

    /// For a file tool working inside Hench's own folder (memory and saved files): whether it writes. Nil for any
    /// other call.
    private func memoryCall(_ tool: String, _ input: JSONValue) -> Bool? {
        let name = StepDescriber.bareName(tool)
        guard name.hasPrefix("file_"), let path = input["path"]?.stringValue else { return nil }
        let full = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        let root = home.root.standardizedFileURL.path
        guard full == root || full.hasPrefix(root + "/") else { return nil }
        return !["file_read", "file_list", "file_stat", "file_search"].contains(name)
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

    private func finish(_ taskID: String, failure: String?) {
        guard let run = running, run.taskID == taskID else { return }
        running = nil
        ProcessInfo.processInfo.endActivity(run.activity)
        stayAwake?.setWorking(false)
        var task = threads[run.threadID]?.event("\(taskID)-task") ?? LinkEvent(id: "\(taskID)-task", kind: "task", taskID: taskID)
        task.endedAt = LinkClock.nowMs()
        task.at = task.endedAt ?? task.at
        // The planner handed over what can only be done in a window: the task waits for an unlock, without Claude.
        let waits = run.run.wasStopped || (threads[run.threadID]?.isHidden ?? true) ? nil : run.waitsForUnlock
        if let waits {
            task.status = "waiting"
            task.endedAt = nil
            task.error = nil
            threads[run.threadID]?.unlockWaits.append(LinkUnlockWait(taskID: taskID, task: waits, since: LinkClock.nowMs()))
        } else if run.run.wasStopped {
            task.status = "stopped"
            task.summary = "Stopped"
        } else if let failure {
            task.status = "failed"
            task.error = failure
        } else {
            task.status = "done"
            let words = threads[run.threadID]?.events.last { $0.taskID == taskID && $0.kind == "assistant" }?.text
            task.summary = words.map { StepDescriber.trim($0, 300) }
        }
        if let wait = proactiveWaits.removeValue(forKey: taskID) {
            let words = threads[run.threadID]?.events.last { $0.taskID == taskID && $0.kind == "assistant" && !($0.text ?? "").isEmpty }?.text
            if proactiveTimedOut.remove(taskID) != nil {
                wait.resume(returning: .failed("It took too long."))
            } else if task.status == "stopped" {
                wait.resume(returning: .interrupted)
            } else {
                wait.resume(returning: failure.map(ProactiveTurnEnd.failed) ?? .answered(words ?? ""))
            }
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
        // A sign-in still waiting is over: the work it was for ended.
        if let signIns, shownSignIns.values.contains(where: { $0.taskID == taskID }) { Task { await signIns.stopAll() } }
        // An approval nobody answered can't approve anything now.
        let unanswered = shownApprovals.filter { $0.value.threadID == run.threadID }.map(\.key)
        Task { [host] in for id in unanswered { await host.approvals.cancel(id: id) } }
        if waits != nil, !run.resumed {
            // Once per task, after the planner's own words: its own text, so the person is told (and notified) like
            // any text from Hench. A turn that picks the work up and has to wait again says nothing more.
            var text = LinkEvent(id: "\(taskID)-waiting", kind: "assistant")
            text.text = Self.waitingText
            text.streaming = false
            emit(text, in: run.threadID)
        }
        // The thread's status first, so the summary that goes with the task's end (to iCloud) already has it.
        threads[run.threadID]?.status = task.status == "failed" ? "failed" : "idle"
        emit(task, in: run.threadID)
        save(run.threadID)
        broadcastStatusIfChanged()
        startNext()
    }

    // MARK: Approvals

    private func watchApprovals() async {
        let pending = await host.approvals.pending()
        let pendingIDs = Set(pending.map(\.id))
        if let run = running, runningHidden {
            // Hench's own turns only read: anything that would send, buy, delete or close is refused, never asked.
            for request in pending where request.taskID == nil && request.createdAtMs >= run.startedAt {
                try? await host.approvals.deny(id: request.id)
            }
        } else if let run = running {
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
        event.title = ApprovalText.title(risks: risks, app: appName, op: request.op)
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

    private func respond(_ id: String, approve: Bool, caller: Caller) async throws {
        guard let request = await host.approvals.get(id), await host.approvals.decision(for: id) == nil else {
            throw LinkError.notFound("This was already answered, or it expired.")
        }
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

    // MARK: Signing in

    /// Shows a sign-in request as a card in the conversation whose work asked for it, or shows how it changed; the step
    /// that asked names the site as it goes ("Waiting for you to sign in to github.com on your iPhone", then "Signed in
    /// to github.com"). False for a new request when no work of the person's runs to show it in. Never holds a value.
    private func showSignIn(_ request: SignInRequest) -> Bool {
        if shownSignIns[request.id] == nil {
            guard let run = running, !runningHidden, !request.status.isFinal else { return false }
            let step = run.steps.values.filter { StepDescriber.bareName($0.tool) == SignInOperation.name }.max { $0.started < $1.started }
            shownSignIns[request.id] = ShownSignIn(threadID: run.threadID, eventID: "\(run.taskID)-signin-\(request.id)", taskID: run.taskID,
                                                   stepID: step?.eventID, request: request)
        }
        guard var shown = shownSignIns[request.id] else { return false }
        shown.request = request
        shownSignIns[request.id] = request.status.isFinal ? nil : shown
        var event = threads[shown.threadID]?.event(shown.eventID) ?? LinkEvent(id: shown.eventID, kind: "sign_in", taskID: shown.taskID)
        event.signInID = request.id
        event.site = request.site
        event.title = request.title
        event.detail = request.reason.isEmpty ? nil : request.reason
        event.fields = request.fields.map(\.rawValue)
        event.status = request.status.rawValue
        event.attempt = request.attempt
        event.note = request.note
        event.expiresAt = request.expiresAt
        emit(event, in: shown.threadID)
        if let stepID = shown.stepID, var step = threads[shown.threadID]?.event(stepID) {
            step.title = Self.signInStepTitle(request)
            emit(step, in: shown.threadID)
        }
        return true
    }

    /// How the step that asked reads, as the sign-in goes.
    static func signInStepTitle(_ request: SignInRequest) -> String {
        let site = request.site
        let code = request.fields == [.code]
        switch request.status {
        case .pending: return code ? "Waiting for your code for \(site) on your iPhone" : "Waiting for you to sign in to \(site) on your iPhone"
        case .signingIn: return code ? "Entering your code for \(site)" : "Signing in to \(site)"
        case .signedIn: return "Signed in to \(site)"
        case .sent: return code ? "Code sent to \(site)" : "Sent to \(site)"
        case .failed: return "Couldn’t sign in to \(site)"
        case .cancelled: return "Didn’t sign in to \(site)"
        case .expired: return "No sign-in to \(site) in time"
        }
    }

    // MARK: Live view

    /// The live picture of the window the task works in: to phones on the local network that watch, up to 3 a second;
    /// and to the observer (for phones watching through iCloud), at most one every `cloudFrameInterval`.
    private func sendLiveFrame() async {
        guard let run = running, !runningHidden, run.liveBrowser || run.liveTarget != nil else { return }
        let now = Date()
        cloudWatchers = cloudWatchers.filter { $0.value > now }
        let toPhones = server.hasWatchers
        let toCloud = observer != nil && !cloudWatchers.isEmpty
            && now.timeIntervalSince(run.lastCloudFrameAt ?? .distantPast) >= Self.cloudFrameInterval
        guard toPhones || toCloud else { return }
        let frame: WindowFrames.Frame
        let app: String
        if run.liveBrowser {
            // Hench's own browser: its page, which needs no Screen Recording and no screen.
            guard let picture = await browserFrame(maxSide: 900, quality: 0.6) else { return }
            frame = picture
            app = BrowserOperations.appName
        } else {
            guard let target = run.liveTarget, let windowID = WindowFrames.window(pid: target.pid, windowID: target.windowID) else { return }
            guard let captured = await WindowFrames.capture(windowID: windowID, maxSide: 900, quality: 0.6) else {
                if !PermissionsReport.current().screenRecording, running?.toldScreenRecording == false {
                    running?.toldScreenRecording = true
                    emit(.notice("\(run.taskID)-screen", "info",
                                 "To show the window live, give Hench Screen Recording permission on the computer: System Settings › Privacy & Security › Screen & System Audio Recording.",
                                 taskID: run.taskID, settingsPane: "screen_recording"), in: run.threadID)
                }
                return
            }
            frame = captured
            app = target.pid.flatMap { RunningApps.info($0)?.name } ?? ""
        }
        let fingerprint = frame.jpeg.hashValue
        guard running?.taskID == run.taskID else { return }
        if toPhones, running?.lastFrame != fingerprint {
            running?.lastFrame = fingerprint
            running?.frameSeq += 1
            server.sendFrame([
                "type": "frame", "task_id": run.taskID, "app": app, "window": frame.title, "width": frame.width, "height": frame.height,
                "format": "jpeg", "data": frame.jpeg.base64EncodedString(), "seq": running?.frameSeq ?? 0, "at": LinkClock.nowMs(),
            ])
        }
        if toCloud {
            // Counted even when the picture is unchanged, so an unchanging window is not captured for iCloud 3 times a second.
            running?.lastCloudFrameAt = now
            guard running?.lastCloudFrame != fingerprint else { return }
            running?.lastCloudFrame = fingerprint
            running?.frameSeq += 1
            observer?(.frame(LinkFrame(taskID: run.taskID, app: app, window: frame.title, width: frame.width, height: frame.height,
                                       seq: running?.frameSeq ?? 0, at: LinkClock.nowMs(), jpeg: frame.jpeg)))
        }
    }

    /// The page in Hench's browser, as a live frame.
    private func browserFrame(maxSide: Int, quality: Double) async -> WindowFrames.Frame? {
        guard let browserPicture, let picture = await browserPicture(maxSide, quality) else { return nil }
        return WindowFrames.Frame(jpeg: picture.jpeg, width: picture.width, height: picture.height, title: picture.title)
    }

    // MARK: Threads

    private func emit(_ event: LinkEvent, in threadID: String) {
        guard var thread = threads[threadID] else { return }
        let stored = thread.upsert(event)
        threads[threadID] = thread
        if !thread.isHidden {
            server.broadcast(["type": "event", "thread_id": threadID, "event": LinkWire.object(stored)])
            tell(.event(threadID: threadID, event: stored, thread: thread.summary))
        }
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
        var loaded: [(thread: LinkThread, url: URL)] = files.filter { $0.pathExtension == "json" }.compactMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(LinkThread.self, from: $0) }.map { ($0, url) }
        }
        loaded.sort { $0.thread.updatedAt > $1.thread.updatedAt }
        var threads: [String: LinkThread] = [:]
        let now = LinkClock.nowMs()
        for (stored, url) in loaded.prefix(200) {
            var thread = stored
            // Hench quit while it ran. Messages still waiting are answered once Hench is free again.
            if thread.status == "running" { thread.status = "failed" }
            // Kept ended on disk too, so the next start doesn't end it again.
            if endInterrupted(&thread, at: now) { try? writePrivately(thread, to: url) }
            threads[thread.id] = thread
        }
        return threads
    }

    /// What was going on when Hench quit (a task, its steps, words still coming) ended with it. Recorded as ended,
    /// with new seqs, so phones that saw it running hear that it ended (otherwise their typing dots stay for good).
    @discardableResult
    static func endInterrupted(_ thread: inout LinkThread, at now: Int64) -> Bool {
        var changed = false
        for event in thread.events {
            var ended = event
            switch (event.kind, event.status) {
            case ("task", "running"):
                ended.status = "failed"
                ended.error = "Hench restarted before it finished."
                ended.endedAt = now
                ended.at = now
            case ("step", "running"):
                ended.status = "failed"
                ended.error = "Didn't finish"
            default:
                guard event.kind == "assistant", event.streaming == true else { continue }
                ended.streaming = false
            }
            thread.upsert(ended)
            changed = true
        }
        return changed
    }

    static func errorText(_ output: String, _ parsed: JSONValue?) -> String {
        let message = parsed?["error"]?["message"]?.stringValue ?? parsed?["message"]?.stringValue ?? parsed?["error"]?.stringValue ?? output
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Error: ", "MCP error -32000: ", "MCP error -32603: "] where text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        return StepDescriber.trim(text, 200)
    }

    static func macID(in directory: URL) -> String {
        let url = directory.appendingPathComponent("mac-id")
        if let id = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? id.write(to: url, atomically: true, encoding: .utf8)
        return id
    }

}
