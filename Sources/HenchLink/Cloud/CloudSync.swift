import CryptoKit
import Foundation
import HostKit

/// An iPhone that reaches this Mac through iCloud: its `Device` record.
public struct CloudDevice: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var model: String
    public var os: String
    public var app: String
    public var seenAt: Date?
}

/// Hench Cloud on the Mac (docs/hench-cloud.md): mirrors the conversation into the person's private iCloud database
/// and answers the requests phones leave there, so any iPhone on the same Apple ID reaches Hench from anywhere, with no
/// server of ours. It keeps:
///
/// - `Thread` and `Event` records: every thread and event the coordinator emits, gathered for 300 ms so streaming
///   text and step status coalesce (a finished message from Hench, an approval and a reply go at once);
/// - the `Mac` record: who this Mac is, its status, how to reach it on the local network, renewed every 5 minutes;
/// - `Reply` records: each `Command` handled once, in `at` order, as a request from device `icloud:<device id>`;
/// - `Frame` records: the live picture, at most every 3 seconds, while a phone watches through iCloud;
/// - `Alert` records: what the person should be told now, which the phone shows as a notification;
/// - `Action` records: what Hench asks of an iPhone reached through iCloud (docs/hench-device.md), deleted once answered
///   or after two minutes.
///
/// "Allow iPhones on my Apple ID" off: commands are ignored and nothing is written but the `Mac` record, which says so.
public actor CloudSync: PhoneActionMailbox {
    public struct Timing: Sendable {
        /// How long changes gather before they are saved together.
        public var window: TimeInterval = 0.3
        /// How often to fetch, in case a push was missed.
        public var fetchEvery: TimeInterval = 10
        /// How often the `Mac` record's `seenAt` is renewed and old replies and alerts are deleted.
        public var renewEvery: TimeInterval = 5 * 60
        /// How long an action for an iPhone stays in iCloud unanswered.
        public var actionLifetime: TimeInterval = 2 * 60

        public init(window: TimeInterval = 0.3, fetchEvery: TimeInterval = 10, renewEvery: TimeInterval = 5 * 60,
                    actionLifetime: TimeInterval = 2 * 60) {
            self.window = window; self.fetchEvery = fetchEvery; self.renewEvery = renewEvery; self.actionLifetime = actionLifetime
        }
    }

    /// The setting "Allow iPhones on my Apple ID" (on unless turned off).
    public static let allowsPhonesKey = "AllowsiCloudPhones"
    static let replyLifetime: TimeInterval = 60 * 60
    static let alertLifetime: TimeInterval = 24 * 60 * 60
    /// A `sign_in.respond` command older than this is refused (and deleted, as every one is, as soon as it is read).
    static let signInLifetime: TimeInterval = 2 * 60
    /// How long a handled command's name is kept, so a copy fetched again is never handled twice.
    static let handledLifetime: TimeInterval = 7 * 24 * 60 * 60
    /// The most JSON one record carries: a record holds at most 1 MB.
    static let largestJSON = 900_000
    static let alertLength = 300

    public nonisolated let macID: String
    private nonisolated let macName: String
    private nonisolated let version: String
    private let coordinator: LinkCoordinator
    private let store: CloudStore
    private let directory: URL
    private let defaults: UserDefaults
    private let timing: Timing
    private let log = HostLog.logger("cloud")

    private var state: CloudState
    private var allows: Bool
    private var started = false
    private var status: LinkStatus?
    private var lan: JSONValue = .null
    private var devices: [String: CloudDevice] = [:]
    /// Each running task's last message from Hench: what its alert says when it ends.
    private var lastMessage: [String: (eventID: String, text: String)] = [:]
    /// Changes waiting to be saved, in order.
    private var saves: [String: CloudRecord] = [:]
    private var saveOrder: [String] = []
    private var deletes: [String] = []
    private var flushTimer: Task<Void, Never>?
    private var stateTimer: Task<Void, Never>?
    /// Commands fetched and not yet handled.
    private var commands: [CloudRecord] = []
    private var handlingCommands = false
    /// While everything is mirrored again, the coordinator's changes wait here, then follow in order.
    private var reconciling = false
    private var held: [LinkChange] = []
    private var changes: AsyncStream<LinkChange>.Continuation?
    private var loops: [Task<Void, Never>] = []

    /// `directory` keeps what was written to iCloud, and the commands handled, between runs.
    public init(coordinator: LinkCoordinator, store: CloudStore, directory: URL, defaults: UserDefaults = .standard,
                timing: Timing = Timing()) {
        self.coordinator = coordinator
        self.store = store
        self.directory = directory
        self.defaults = defaults
        self.timing = timing
        macID = coordinator.server.macID
        macName = coordinator.server.macName
        version = coordinator.version
        allows = defaults.object(forKey: Self.allowsPhonesKey) as? Bool ?? true
        state = (try? Data(contentsOf: directory.appendingPathComponent("state.json")))
            .flatMap { try? JSONDecoder().decode(CloudState.self, from: $0) } ?? CloudState()
    }

    // MARK: Running

    public func start() async {
        guard !started else { return }
        started = true
        let (stream, continuation) = AsyncStream.makeStream(of: LinkChange.self)
        changes = continuation
        await coordinator.observe { continuation.yield($0) }
        await store.start { [weak self] event in await self?.received(event) }
        await coordinator.phone.attach(cloud: self)
        status = await coordinator.status()
        lan = currentLAN()
        // Pictures left from the last run: nothing is uploading them now.
        sweepFrames(olderThan: 0)
        if allows {
            await reconcile()
            dropIgnoredCommands()
        }
        enqueueMac()
        await cleanUp(now: Date())
        await flush()
        // Changes since the mirror above follow it, in order.
        loops = [
            Task { [weak self] in for await change in stream { await self?.apply(change) } },
            repeating(every: timing.fetchEvery) { await $0.tick() },
            repeating(every: timing.renewEvery) { await $0.renew() },
        ]
        let line = allows ? "Hench Cloud is on" : "Hench Cloud is on, with iPhones on this Apple ID not allowed"
        log.info("\(line, privacy: .public)")
    }

    public func stop() async {
        loops.forEach { $0.cancel() }
        loops = []
        changes?.finish()
        changes = nil
        await coordinator.observe { _ in }
        await coordinator.phone.detach(cloud: self)
        await flush()
        await store.stop()
        saveState()
        started = false
    }

    /// Stops, then deletes everything Hench keeps in this iCloud (see `CloudStore.eraseAll`). Throws when iCloud can't
    /// be reached, so the caller can say so instead of leaving a copy behind; sync stays stopped either way.
    public func eraseAll() async throws {
        await stop()
        try await store.eraseAll()
    }

    /// Fetches now: on a push, so a phone's command is answered at once.
    public func fetchNow() async {
        await store.fetch()
    }

    private func repeating(every seconds: TimeInterval, _ body: @escaping @Sendable (CloudSync) async -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                await body(self)
            }
        }
    }

    /// Every few seconds: fetch (a push may have been missed), and tell phones if the Mac's addresses changed.
    private func tick() async {
        await store.fetch()
        let now = currentLAN()
        if now != lan {
            lan = now
            if allows {
                enqueueMac()
                scheduleFlush()
            }
        }
    }

    /// Every few minutes: the Mac is still here, and old replies and alerts go.
    private func renew() async {
        if allows { enqueueMac() }
        await cleanUp(now: Date())
        await flush()
    }

    // MARK: The setting

    public var allowsPhones: Bool { allows }

    /// Turns "Allow iPhones on my Apple ID" on or off. Off: commands are ignored, nothing more is written, and the
    /// `Mac` record says so. On again: what changed meanwhile is written, and commands left meanwhile are deleted
    /// unanswered.
    public func setAllowsPhones(_ on: Bool) async {
        guard on != allows else { return }
        allows = on
        defaults.set(on, forKey: Self.allowsPhonesKey)
        if on {
            dropIgnoredCommands()
            await reconcile()
        } else {
            saves = [:]
            saveOrder = []
            deletes = []
            commands = []
        }
        enqueueMac()
        saveState()
        await flush()
    }

    /// The iPhones that reach this Mac through iCloud, by name.
    public func phones() -> [CloudDevice] {
        devices.values.sorted { $0.name < $1.name }
    }

    // MARK: Alerts

    /// Tells the person something now: an `Alert` record, which their iPhone shows as a notification (title "Hench"
    /// unless given, body trimmed to 300 characters). `threadID` and `eventID` say where it leads in the conversation.
    public func postAlert(title: String = "Hench", body: String, threadID: String = LinkThread.mainID, eventID: String = "") async {
        guard allows, let record = alertRecord(title: title, body: body, threadID: threadID, eventID: eventID) else { return }
        enqueue(record)
        await flush()
    }

    private func alertRecord(title: String, body: String, threadID: String, eventID: String) -> CloudRecord? {
        // A notification can't draw markdown: its words, without the symbols.
        let text = MarkdownText.plain(body).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let name = "alert.\(macID).\(UUID().uuidString.lowercased())"
        state.alerts[name] = Self.ms(Date())
        saveStateSoon()
        return CloudRecord(type: "Alert", name: name,
                           plain: ["mac": .string(macID), "thread": .string(threadID), "event": .string(eventID)],
                           encrypted: ["title": Self.trim(title, Self.alertLength), "body": Self.trim(text, Self.alertLength)])
    }

    /// The alert an event calls for, once: Hench's last message when a task ends, a message Hench sends on its own, an
    /// approval waiting, a task that failed.
    private func alert(for event: LinkEvent, in threadID: String) -> CloudRecord? {
        let key = "\(threadID)/\(event.id)"
        guard state.alerted[key] == nil else { return nil }
        var title = "Hench"
        var body: String?
        var eventID = event.id
        switch (event.kind, event.status) {
        case ("assistant", _) where event.taskID == nil && event.streaming != true:
            body = event.text
        case ("approval", "pending"?):
            title = event.title ?? title
            body = event.detail ?? event.title
        case ("sign_in", "pending"?):
            // "Sign in to github.com", and why: never a value.
            title = event.title ?? title
            body = event.detail ?? "Hench needs you to sign in."
        case ("task", "done"?):
            if let last = event.taskID.flatMap({ lastMessage[$0] }) {
                body = last.text
                eventID = last.eventID
            } else {
                body = event.summary
            }
        case ("task", "failed"?):
            body = event.error.map { "Hench couldn't finish: \($0)" } ?? "Hench couldn't finish that."
        default:
            return nil
        }
        guard let body, let record = alertRecord(title: title, body: body, threadID: threadID, eventID: eventID) else { return nil }
        state.alerted[key] = Self.ms(Date())
        return record
    }

    // MARK: The coordinator's changes

    /// Mirrors one change. Changes come in order; while everything is mirrored again they wait, then follow.
    func apply(_ change: LinkChange) async {
        if reconciling {
            held.append(change)
            return
        }
        await mirror(change)
    }

    private func mirror(_ change: LinkChange) async {
        switch change {
        case .status(let status):
            self.status = status
            guard allows else { return }
            enqueueMac()
            scheduleFlush()
        case .event(let threadID, let event, let thread):
            if event.kind == "assistant", let taskID = event.taskID, let text = event.text, !text.isEmpty {
                lastMessage[taskID] = (event.id, text)
            }
            guard allows else { return }
            enqueue(eventRecord(event, threadID: threadID))
            enqueue(threadRecord(thread))
            var now = (event.kind == "assistant" && event.streaming != true) || (event.kind == "approval" && event.status == "pending")
                || event.kind == "sign_in"
            if let alert = alert(for: event, in: threadID) {
                enqueue(alert)
                now = true
            }
            if event.kind == "task", event.status != "running", let taskID = event.taskID {
                lastMessage[taskID] = nil
                endFrames(of: taskID)
            }
            if now { await flush() } else { scheduleFlush() }
        case .threadDeleted(let id):
            guard allows else { return }
            let prefix = "event.\(macID).\(id)."
            for name in state.mirrored.keys where name.hasPrefix(prefix) { enqueueDelete(name) }
            for name in saveOrder where name.hasPrefix(prefix) { enqueueDelete(name) }
            enqueueDelete(threadName(id))
            scheduleFlush()
        case .frame(let frame):
            guard allows else { return }
            writeFrame(frame)
        }
    }

    /// Mirrors every thread and event as they are now, and deletes what iCloud has of this Mac's that is gone (a
    /// thread deleted while iPhones were not allowed, or before Hench last quit). Only what differs from what iCloud
    /// was last known to hold is written.
    func reconcile() async {
        reconciling = true
        let threads = await coordinator.allThreads()
        var wanted: Set<String> = []
        for thread in threads {
            let records = [threadRecord(thread.summary)] + thread.events.map { eventRecord($0, threadID: thread.id) }
            for record in records {
                wanted.insert(record.name)
                if state.mirrored[record.name] != Self.digest(record.encrypted["json"] ?? "") { enqueue(record) }
            }
        }
        for name in state.mirrored.keys where !wanted.contains(name) { enqueueDelete(name) }
        // Pictures of tasks no longer running.
        let current = status?.runningTask.map { frameName($0.taskID) }
        for name in state.frames where name != current { enqueueDelete(name) }
        // Changes that came meanwhile follow, in order (and those that come while they do, after them).
        while !held.isEmpty {
            await mirror(held.removeFirst())
        }
        reconciling = false
    }

    // MARK: Records

    private func threadName(_ id: String) -> String { "thread.\(macID).\(id)" }
    private func frameName(_ taskID: String) -> String { "frame.\(macID).\(taskID)" }
    private var commandPrefix: String { "command.\(macID)." }

    func eventRecord(_ event: LinkEvent, threadID: String) -> CloudRecord {
        var json = Self.json(event)
        if json.utf8.count > Self.largestJSON {
            // Only an approval's picture can make an event this large: it goes without it.
            var smaller = event
            smaller.image = nil
            json = Self.json(smaller)
        }
        return CloudRecord(type: "Event", name: "event.\(macID).\(threadID).\(event.id)",
                           plain: ["mac": .string(macID), "thread": .string(threadID), "seq": .int(Int64(event.seq))],
                           encrypted: ["json": json])
    }

    func threadRecord(_ summary: LinkThreadSummary) -> CloudRecord {
        CloudRecord(type: "Thread", name: threadName(summary.id),
                    plain: ["mac": .string(macID), "updatedAt": .date(Date(timeIntervalSince1970: Double(summary.updatedAt) / 1000))],
                    encrypted: ["json": Self.json(summary)])
    }

    /// `{id, name, version, status, allowsPhones, lan: {hosts, port, fingerprint}}`, seen now.
    func macRecord() -> CloudRecord {
        var info: [String: JSONValue] = ["id": .string(macID), "name": .string(macName), "version": .string(version),
                                         "allowsPhones": .bool(allows), "lan": lan]
        if let status, let value = try? JSONValue.encode(status) { info["status"] = value }
        return CloudRecord(type: "Mac", name: "mac.\(macID)", plain: ["seenAt": .date(Date())],
                           encrypted: ["info": JSONValue.object(info).jsonString()])
    }

    private func enqueueMac() {
        enqueue(macRecord())
    }

    /// How a phone on the same network reaches this Mac straight: what `device.link` and pairing give it.
    private func currentLAN() -> JSONValue {
        guard let port = coordinator.server.port else { return .null }
        return ["hosts": .array(LinkAddresses.current().map(JSONValue.string)), "port": .number(Double(port)),
                "fingerprint": .string(coordinator.server.identity.fingerprint)]
    }

    // MARK: The live picture

    private var framesDirectory: URL { directory.appendingPathComponent("frames", isDirectory: true) }

    /// Writes the picture as the task's `Frame` record: its JPEG as the asset `image`, the rest of the `frame` push as
    /// `meta`. CloudKit reads the file while it uploads, so older pictures' files are removed only a minute later.
    private func writeFrame(_ frame: LinkFrame) {
        let folder = framesDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        sweepFrames(olderThan: 60)
        let file = folder.appendingPathComponent("\(frame.taskID)-\(frame.seq).jpg")
        guard (try? frame.jpeg.write(to: file, options: .atomic)) != nil else { return }
        let meta: JSONValue = [
            "type": "frame", "task_id": .string(frame.taskID), "app": .string(frame.app), "window": .string(frame.window),
            "width": .number(Double(frame.width)), "height": .number(Double(frame.height)), "format": "jpeg",
            "seq": .number(Double(frame.seq)), "at": .number(Double(frame.at)),
        ]
        let name = frameName(frame.taskID)
        if !state.frames.contains(name) {
            state.frames.append(name)
            saveStateSoon()
        }
        enqueue(CloudRecord(type: "Frame", name: name,
                            plain: ["seq": .int(Int64(frame.seq)), "at": .date(Date(timeIntervalSince1970: Double(frame.at) / 1000))],
                            encrypted: ["meta": meta.jsonString()], assets: ["image": file]))
        scheduleFlush()
    }

    /// The task ended: its picture goes.
    private func endFrames(of taskID: String) {
        let name = frameName(taskID)
        guard state.frames.contains(name) || saves[name] != nil else { return }
        enqueueDelete(name)
        sweepFrames(olderThan: 60)
    }

    /// Removes pictures' files written more than `seconds` ago.
    private func sweepFrames(olderThan seconds: TimeInterval) {
        let files = (try? FileManager.default.contentsOfDirectory(at: framesDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(modified) >= seconds { try? FileManager.default.removeItem(at: file) }
        }
    }

    // MARK: Saving

    private func enqueue(_ record: CloudRecord) {
        deletes.removeAll { $0 == record.name }
        if saves.updateValue(record, forKey: record.name) == nil { saveOrder.append(record.name) }
    }

    private func enqueueDelete(_ name: String) {
        if saves.removeValue(forKey: name) != nil { saveOrder.removeAll { $0 == name } }
        if !deletes.contains(name) { deletes.append(name) }
    }

    /// Saves what is waiting once the window has passed, so changes in quick succession go together.
    private func scheduleFlush() {
        guard flushTimer == nil else { return }
        let window = timing.window
        flushTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(window * 1_000_000_000))
            await self?.flushFromTimer()
        }
    }

    private func flushFromTimer() async {
        flushTimer = nil
        await flush()
    }

    /// Hands what is waiting to the store and sends it. The window's timer is left to fire: it then finds less, or
    /// nothing, to send.
    func flush() async {
        let records = saveOrder.compactMap { saves[$0] }
        let removed = deletes
        saves = [:]
        saveOrder = []
        deletes = []
        guard !records.isEmpty || !removed.isEmpty else { return }
        if !records.isEmpty { await store.save(records) }
        if !removed.isEmpty { await store.delete(removed) }
        await store.send()
    }

    // MARK: What the store tells

    func received(_ event: CloudStoreEvent) async {
        switch event {
        case .fetched(let saved, let deleted):
            for record in saved {
                switch record.type {
                case "Command" where record.name.hasPrefix(commandPrefix) && record.plain["mac"]?.string == macID:
                    if !commands.contains(where: { $0.name == record.name }) { commands.append(record) }
                case "Device":
                    if let device = Self.device(record) {
                        devices[device.id] = device
                        if allows, let seen = device.seenAt { await coordinator.phone.seen(throughCloud: device.id, at: seen) }
                    }
                default:
                    break
                }
            }
            for (name, type) in deleted {
                switch type {
                case "Command": commands.removeAll { $0.name == name }
                case "Reply": state.replies[name] = nil
                case "Alert": state.alerts[name] = nil
                case "Action": state.actions[name] = nil
                case "Device": devices[String(name.dropFirst("device.".count))] = nil
                default: break
                }
            }
            await handleCommands()
        case .sent(let saved, let deleted):
            for record in saved where record.type == "Thread" || record.type == "Event" {
                state.mirrored[record.name] = Self.digest(record.encrypted["json"] ?? "")
            }
            for name in deleted {
                state.mirrored[name] = nil
                state.replies[name] = nil
                state.alerts[name] = nil
                state.actions[name] = nil
                state.frames.removeAll { $0 == name }
            }
            saveStateSoon()
        case .reset:
            // iCloud has nothing of this Mac's now. Commands handled stay handled.
            log.info("iCloud was reset; writing everything again")
            state.mirrored = [:]
            state.replies = [:]
            state.alerts = [:]
            state.actions = [:]
            state.frames = []
            saveState()
            if allows { await reconcile() }
            enqueueMac()
            await flush()
        }
    }

    // MARK: Commands

    /// Handles the commands fetched, one at a time, oldest `at` first.
    private func handleCommands() async {
        guard !handlingCommands else { return }
        handlingCommands = true
        defer { handlingCommands = false }
        while let index = commands.indices.min(by: { Self.isEarlier(commands[$0], commands[$1]) }) {
            let command = commands.remove(at: index)
            await handle(command)
        }
    }

    private static func isEarlier(_ a: CloudRecord, _ b: CloudRecord) -> Bool {
        let first = a.plain["at"]?.date ?? .distantPast, second = b.plain["at"]?.date ?? .distantPast
        return first != second ? first < second : a.name < b.name
    }

    /// One command, as a request from a paired phone: its `Reply` is exactly the local network's `result`, and the
    /// command is deleted. It is marked handled before it is handled, so it is never handled twice, even if Hench quits
    /// halfway (the phone then sees it time out, as not delivered).
    private func handle(_ command: CloudRecord) async {
        let name = command.name
        if state.handled[name] != nil {
            // Fetched again before its deletion reached iCloud.
            if allows, !state.ignored.contains(name) {
                enqueueDelete(name)
                scheduleFlush()
            }
            return
        }
        state.handled[name] = Self.ms(Date())
        let request = (try? JSONValue.parse(command.encrypted["json"] ?? "")) ?? .null
        let signingIn = request["type"]?.stringValue == "sign_in.respond"
        if signingIn {
            // What they sent to sign in leaves iCloud now, before it is used (or not), and is never kept here.
            enqueueDelete(name)
            await flush()
        }
        guard allows else {
            if !signingIn { state.ignored.append(name) }
            saveState()
            return
        }
        saveState()
        let phone = command.plain["device"]?.string ?? ""
        var result: [String: JSONValue] = ["type": "result"]
        if let id = request["id"], !id.isNull { result["id"] = id }
        do {
            guard let type = request["type"]?.stringValue, !phone.isEmpty else {
                throw LinkError.invalid("The request is not a JSON object with a type")
            }
            if signingIn, Date().timeIntervalSince(command.plain["at"]?.date ?? .distantPast) > Self.signInLifetime {
                throw LinkError.notFound("That sign-in came too late.")
            }
            result["data"] = try await coordinator.handleCloud(type, request, device: cloudDevice(phone))
            result["ok"] = true
        } catch {
            let failure = error as? LinkError ?? LinkError("internal", "\(error)")
            result["ok"] = false
            result["error"] = ["code": .string(failure.code), "message": .string(failure.message)]
        }
        let reply = CloudRecord(type: "Reply", name: "reply.\(macID).\(name.dropFirst(commandPrefix.count))",
                                plain: ["mac": .string(macID), "device": .string(phone)],
                                encrypted: ["json": JSONValue.object(result).jsonString()])
        state.replies[reply.name] = Self.ms(Date())
        enqueue(reply)
        enqueueDelete(name)
        await flush()
    }

    /// The phone as the coordinator sees a request from it: `icloud:<device id>`, named by its `Device` record.
    private func cloudDevice(_ phone: String) -> PairedDevice {
        let known = devices[phone]
        return PairedDevice(id: LinkCoordinator.cloudDevicePrefix + phone, name: known?.name ?? "iPhone", model: known?.model ?? "",
                            os: known?.os ?? "", appVersion: known?.app ?? "", tokenHash: "", pairedAt: 0,
                            lastSeenAt: known?.seenAt.map(Self.ms) ?? 0)
    }

    /// Commands left while iPhones were not allowed are deleted, never answered.
    private func dropIgnoredCommands() {
        state.ignored.forEach(enqueueDelete)
        state.ignored = []
        saveStateSoon()
    }

    // MARK: Actions for an iPhone

    private func actionName(_ id: String) -> String { "action.\(macID).\(id)" }

    /// Saves an action for an iPhone reached through iCloud: the `action` push as an `Action` record, sent at once. It
    /// is deleted when answered (`remove`), or after two minutes if it never is.
    public func post(_ action: JSONValue, id: String, phone: String) async -> Bool {
        guard allows else { return false }
        let name = actionName(id)
        state.actions[name] = Self.ms(Date())
        saveStateSoon()
        enqueue(CloudRecord(type: "Action", name: name, plain: ["mac": .string(macID), "device": .string(phone), "at": .date(Date())],
                            encrypted: ["json": action.jsonString()]))
        await flush()
        let lifetime = timing.actionLifetime
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(lifetime * 1_000_000_000))
            await self?.expireAction(name)
        }
        return true
    }

    public func remove(actionID: String) async {
        let name = actionName(actionID)
        guard state.actions[name] != nil || saves[name] != nil else { return }
        enqueueDelete(name)
        await flush()
    }

    private func expireAction(_ name: String) async {
        guard allows, state.actions[name] != nil else { return }
        enqueueDelete(name)
        await flush()
    }

    // MARK: Cleaning up

    /// Deletes replies older than an hour (the phone deletes those it read), alerts older than a day and actions no
    /// phone answered, and forgets what no longer needs remembering.
    func cleanUp(now: Date) async {
        let ms = Self.ms(now)
        state.handled = state.handled.filter { Double(ms - $0.value) < Self.handledLifetime * 1000 }
        state.alerted = state.alerted.filter { Double(ms - $0.value) < Self.alertLifetime * 1000 }
        guard allows else { return }
        for (name, at) in state.replies where Double(ms - at) >= Self.replyLifetime * 1000 { enqueueDelete(name) }
        for (name, at) in state.alerts where Double(ms - at) >= Self.alertLifetime * 1000 { enqueueDelete(name) }
        for (name, at) in state.actions where Double(ms - at) >= timing.actionLifetime * 1000 { enqueueDelete(name) }
        saveStateSoon()
        await flush()
    }

    // MARK: State

    private var stateURL: URL { directory.appendingPathComponent("state.json") }

    private func saveState() {
        stateTimer?.cancel()
        stateTimer = nil
        try? writePrivately(state, to: stateURL)
    }

    private func saveStateSoon() {
        guard stateTimer == nil else { return }
        stateTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.saveState()
        }
    }

    // MARK: Helpers

    static func json<T: Encodable>(_ value: T) -> String {
        (try? LinkWire.encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func ms(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

    /// At most `limit` characters, line breaks kept.
    static func trim(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }

    static func device(_ record: CloudRecord) -> CloudDevice? {
        let info = (try? JSONValue.parse(record.encrypted["info"] ?? "")) ?? .null
        guard let id = info["id"]?.stringValue ?? (record.name.hasPrefix("device.") ? String(record.name.dropFirst("device.".count)) : nil),
              !id.isEmpty else { return nil }
        return CloudDevice(id: id, name: info["name"]?.stringValue ?? "iPhone", model: info["model"]?.stringValue ?? "",
                           os: info["os"]?.stringValue ?? "", app: info["app"]?.stringValue ?? "", seenAt: record.plain["seenAt"]?.date)
    }
}

/// What Hench Cloud keeps between runs.
struct CloudState: Codable {
    /// `Thread` and `Event` records in iCloud: a digest of the JSON each was last confirmed to hold.
    var mirrored: [String: String] = [:]
    /// Commands handled (or ignored), by name, and when.
    var handled: [String: Int64] = [:]
    /// Commands that came while iPhones were not allowed: deleted, unanswered, once they are.
    var ignored: [String] = []
    /// `Reply` and `Alert` records written, and when: deleted after an hour and a day.
    var replies: [String: Int64] = [:]
    var alerts: [String: Int64] = [:]
    /// Events already alerted (`<thread>/<event>`), and when.
    var alerted: [String: Int64] = [:]
    /// `Frame` records written and not yet deleted.
    var frames: [String] = []
    /// `Action` records written and not yet deleted, and when.
    var actions: [String: Int64] = [:]

    init() {}

    /// What an earlier version kept is read as it was; what it didn't know of starts empty.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mirrored = try container.decodeIfPresent([String: String].self, forKey: .mirrored) ?? [:]
        handled = try container.decodeIfPresent([String: Int64].self, forKey: .handled) ?? [:]
        ignored = try container.decodeIfPresent([String].self, forKey: .ignored) ?? []
        replies = try container.decodeIfPresent([String: Int64].self, forKey: .replies) ?? [:]
        alerts = try container.decodeIfPresent([String: Int64].self, forKey: .alerts) ?? [:]
        alerted = try container.decodeIfPresent([String: Int64].self, forKey: .alerted) ?? [:]
        frames = try container.decodeIfPresent([String].self, forKey: .frames) ?? []
        actions = try container.decodeIfPresent([String: Int64].self, forKey: .actions) ?? [:]
    }
}
