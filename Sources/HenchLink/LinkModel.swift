import Foundation
import HostKit

// The types of docs/hench-link.md, as they go over the wire (snake_case, times in milliseconds since 1970).

public struct LinkApp: Codable, Hashable, Sendable {
    public var name: String
    public var bundleID: String?
    public var pid: Int32?

    public init(name: String, bundleID: String? = nil, pid: Int32? = nil) {
        self.name = name; self.bundleID = bundleID; self.pid = pid
    }

    enum CodingKeys: String, CodingKey {
        case name, pid
        case bundleID = "bundle_id"
    }
}

public struct LinkNoticeAction: Codable, Hashable, Sendable {
    public var kind = "open_settings_on_mac"
    /// "accessibility", "screen_recording" or "automation".
    public var pane: String
}

/// Where something came from: a thread, and an event in it.
public struct LinkEventRef: Codable, Hashable, Sendable {
    public var threadID: String
    public var eventID: String

    public init(threadID: String, eventID: String) {
        self.threadID = threadID; self.eventID = eventID
    }

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id", eventID = "event_id"
    }
}

/// One entry of a thread. Kinds: user, branch, assistant, step, memory, approval, sign_in, task, notice; each uses its
/// own fields. An event sent again with the same id replaces the earlier one.
public struct LinkEvent: Codable, Hashable, Sendable {
    public var id: String
    public var seq: Int = 0
    public var at: Int64
    public var taskID: String?
    public var kind: String

    // user, branch, assistant, notice
    public var text: String?
    public var streaming: Bool?
    /// user: waiting for Hench to be free.
    public var queued: Bool?
    /// user: the photos they sent with it.
    public var images: [LinkImage]?
    /// card: what it shows (`LinkCard`); `text` says it in words.
    public var card: JSONValue?
    // branch: the message a side thread started from, and whose it was ("user" or "assistant").
    public var from: LinkEventRef?
    public var role: String?
    // step; memory (title, detail: the file, status)
    public var tool: String?
    public var title: String?
    public var detail: String?
    public var app: LinkApp?
    public var windowID: UInt32?
    public var status: String?
    public var error: String?
    public var elapsedMs: Int?
    // approval
    public var approvalID: String?
    public var risks: [String]?
    public var expiresAt: Int64?
    public var image: String?
    // sign_in (title, detail: the reason, status, expires_at): never what the person enters.
    public var signInID: String?
    public var site: String?
    public var fields: [String]?
    public var attempt: Int?
    public var note: String?
    // task
    public var summary: String?
    public var startedAt: Int64?
    public var endedAt: Int64?
    // notice
    public var level: String?
    public var action: LinkNoticeAction?

    public init(id: String, kind: String, taskID: String? = nil, at: Int64 = LinkClock.nowMs()) {
        self.id = id; self.kind = kind; self.taskID = taskID; self.at = at
    }

    enum CodingKeys: String, CodingKey {
        case id, seq, at, kind, text, streaming, queued, images, card, from, role, tool, title, detail, app, status, error, risks, image, summary,
             level, action
        case taskID = "task_id", windowID = "window_id", elapsedMs = "elapsed_ms", approvalID = "approval_id",
             expiresAt = "expires_at", startedAt = "started_at", endedAt = "ended_at"
        case signInID = "sign_in_id", site, fields, attempt, note
    }

    static func user(_ text: String, id: String = "msg-\(UUID().uuidString.lowercased())") -> LinkEvent {
        var event = LinkEvent(id: id, kind: "user")
        event.text = text
        return event
    }

    static func notice(_ id: String, _ level: String, _ text: String, taskID: String?, settingsPane: String? = nil) -> LinkEvent {
        var event = LinkEvent(id: id, kind: "notice", taskID: taskID)
        event.level = level
        event.text = text
        event.action = settingsPane.map { LinkNoticeAction(pane: $0) }
        return event
    }
}

public struct LinkThreadSummary: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var createdAt: Int64
    public var updatedAt: Int64
    /// "idle", "running" or "failed".
    public var status: String
    public var preview: String
    /// "main" or "side".
    public var kind: String
    public var parent: LinkEventRef?

    enum CodingKeys: String, CodingKey {
        case id, title, status, preview, kind, parent
        case createdAt = "created_at", updatedAt = "updated_at"
    }
}

/// A message Hench sent on its own (texting first), kept for the planner until the thread's next turn.
public struct LinkOwnMessage: Codable, Hashable, Sendable {
    public var text: String
    public var at: Int64

    public init(text: String, at: Int64) {
        self.text = text; self.at = at
    }
}

/// A conversation with Hench: the main thread, or a side thread branched from one message. Its events, and the planner
/// session that its next message resumes. One more, hidden, is where Hench's own turns run (texting first): phones
/// never see it, and it is never mirrored to iCloud.
public struct LinkThread: Codable, Hashable, Sendable {
    public static let mainID = "main"
    public static let proactiveID = "proactive"

    public var id: String
    public var title: String
    public var createdAt: Int64
    public var updatedAt: Int64
    public var status: String
    public var preview: String
    /// "main", "side", or "proactive" (hidden).
    public var kind: String
    public var parent: LinkEventRef?
    public var events: [LinkEvent]
    /// The planner's session id, so the next message continues the same conversation. Never sent to phones.
    public var plannerSession: String?
    /// What Hench sent here on its own since the thread's last turn: the planner hears of it with the next. Never sent
    /// to phones.
    public var ownMessages: [LinkOwnMessage] = []
    /// The memory the planner last saw in this session (a digest), and how many turns ago: memory is sent again when
    /// it changed, and every so often. Never sent to phones.
    public var memoryDigest: String?
    public var turnsSinceMemory: Int = 0
    /// When the planner last heard what's going on on their Mac (seconds since 1970): the next message says what
    /// changed since. Never sent to phones.
    public var contextSeenAt: Double?
    /// Work here that needs the screen, waiting for their computer to be unlocked, oldest first. Never sent to phones.
    public var unlockWaits: [LinkUnlockWait] = []
    /// The next `seq` to give an event.
    public var nextSeq: Int

    public init(id: String = UUID().uuidString.lowercased(), title: String, kind: String = "side", parent: LinkEventRef? = nil,
                now: Int64 = LinkClock.nowMs()) {
        self.id = id; self.title = title; self.kind = kind; self.parent = parent; createdAt = now; updatedAt = now; status = "idle"
        preview = ""; events = []; plannerSession = nil; nextSeq = 1
    }

    public static func main(now: Int64 = LinkClock.nowMs()) -> LinkThread {
        LinkThread(id: mainID, title: "Hench", kind: "main", now: now)
    }

    public static func proactive(now: Int64 = LinkClock.nowMs()) -> LinkThread {
        LinkThread(id: proactiveID, title: "Texting first", kind: "proactive", now: now)
    }

    public var isMain: Bool { kind == "main" }
    /// Hench's own turns: never listed, sent to phones or mirrored.
    public var isHidden: Bool { kind == "proactive" }

    public var summary: LinkThreadSummary {
        LinkThreadSummary(id: id, title: title, createdAt: createdAt, updatedAt: updatedAt, status: status, preview: preview, kind: kind,
                          parent: parent)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        createdAt = try container.decode(Int64.self, forKey: .createdAt)
        updatedAt = try container.decode(Int64.self, forKey: .updatedAt)
        status = try container.decode(String.self, forKey: .status)
        preview = try container.decode(String.self, forKey: .preview)
        // Threads kept before the main thread existed were each a conversation of their own: side threads now.
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "side"
        parent = try container.decodeIfPresent(LinkEventRef.self, forKey: .parent)
        events = try container.decode([LinkEvent].self, forKey: .events)
        plannerSession = try container.decodeIfPresent(String.self, forKey: .plannerSession)
        memoryDigest = try container.decodeIfPresent(String.self, forKey: .memoryDigest)
        turnsSinceMemory = try container.decodeIfPresent(Int.self, forKey: .turnsSinceMemory) ?? 0
        contextSeenAt = try container.decodeIfPresent(Double.self, forKey: .contextSeenAt)
        ownMessages = try container.decodeIfPresent([LinkOwnMessage].self, forKey: .ownMessages) ?? []
        unlockWaits = try container.decodeIfPresent([LinkUnlockWait].self, forKey: .unlockWaits) ?? []
        nextSeq = try container.decode(Int.self, forKey: .nextSeq)
    }

    /// Adds the event, or replaces the one with its id, and gives it the next seq. Returns it as stored.
    @discardableResult
    public mutating func upsert(_ event: LinkEvent) -> LinkEvent {
        var event = event
        event.seq = nextSeq
        nextSeq += 1
        if let index = events.firstIndex(where: { $0.id == event.id }) {
            events[index] = event
        } else {
            events.append(event)
        }
        updatedAt = max(updatedAt, event.at)
        if event.kind == "assistant", let text = event.text, !text.isEmpty { preview = String(text.prefix(140)) }
        if event.kind == "user" || event.kind == "branch", let text = event.text, preview.isEmpty {
            preview = String((text.isEmpty && event.images?.isEmpty == false ? "Photo" : text).prefix(140))
        }
        return event
    }

    public func event(_ id: String) -> LinkEvent? { events.first { $0.id == id } }

    /// What phones get: everything but the planner's session id.
    var wire: [String: Any] {
        var wire: [String: Any] = [
            "id": id, "title": title, "created_at": createdAt, "updated_at": updatedAt, "status": status, "preview": preview,
            "kind": kind, "events": events.map { LinkWire.object($0) },
        ]
        if let parent { wire["parent"] = LinkWire.object(parent) }
        return wire
    }

    /// Hench's work on the Mac in this thread: its tasks that took at least one step.
    var tasks: [LinkTaskSummary] {
        var order: [String] = []
        var steps: [String: [LinkEvent]] = [:]
        var titles: [String: String] = [:]
        var taskEvents: [String: LinkEvent] = [:]
        for event in events {
            guard let taskID = event.taskID else { continue }
            switch event.kind {
            case "step":
                // Searching the web, setting follow-ups, reminders, timers and alarms, opening something on the iPhone and
                // looking up where they are, places or the weather are not work on the Mac.
                if let tool = event.tool, LinkThread.webTools.contains(tool) || LinkThread.quietTools.contains(tool) { continue }
                if steps[taskID] == nil { order.append(taskID) }
                steps[taskID, default: []].append(event)
            case "user":
                if titles[taskID] == nil, let text = event.text { titles[taskID] = text }
            case "task":
                taskEvents[taskID] = event
            default:
                break
            }
        }
        return order.compactMap { taskID in
            guard let taskSteps = steps[taskID], !taskSteps.isEmpty else { return nil }
            let task = taskEvents[taskID]
            var apps: [String] = []
            for step in taskSteps {
                if let name = step.app?.name, !apps.contains(name) { apps.append(name) }
            }
            let title = titles[taskID].map { LinkThread.trimmedTitle($0) } ?? self.title
            return LinkTaskSummary(taskID: taskID, threadID: id, title: title, status: task?.status ?? "running",
                                   startedAt: task?.startedAt ?? taskSteps[0].at, endedAt: task?.endedAt, stepCount: taskSteps.count, apps: apps)
        }
    }

    public static let webTools: Set<String> = ["web_search", "web_fetch", "WebSearch", "WebFetch"]
    /// Tools whose steps are not work on the Mac (docs/hench-device.md): Hench's reply says what they did.
    public static let quietTools: Set<String> = Set([FollowUpOperation.name, MorningBriefOperation.name, "reminders_create", "weather",
                                                     "maps_search", "maps_directions"]
                                                    + PhoneOperations.names)

    static func trimmedTitle(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 80 ? String(line.prefix(79)) + "…" : line
    }

    enum CodingKeys: String, CodingKey {
        case id, title, status, preview, kind, parent, events
        case createdAt = "created_at", updatedAt = "updated_at", plannerSession = "planner_session", nextSeq = "next_seq",
             memoryDigest = "memory_digest", turnsSinceMemory = "turns_since_memory", ownMessages = "own_messages",
             unlockWaits = "unlock_waits", contextSeenAt = "context_seen_at"
    }
}

/// Work Hench did on the Mac: a task with at least one step.
public struct LinkTaskSummary: Codable, Hashable, Sendable {
    public var taskID: String
    public var threadID: String
    /// The message it answered.
    public var title: String
    public var status: String
    public var startedAt: Int64
    public var endedAt: Int64?
    public var stepCount: Int
    /// Apps it worked in, in order.
    public var apps: [String]

    enum CodingKeys: String, CodingKey {
        case title, status, apps
        case taskID = "task_id", threadID = "thread_id", startedAt = "started_at", endedAt = "ended_at", stepCount = "step_count"
    }
}

public struct LinkPlannerStatus: Codable, Hashable, Sendable {
    public var kind = "claude_code"
    public var available: Bool
    public var signedIn: Bool
    public var model: String
    public var detail: String?

    enum CodingKeys: String, CodingKey {
        case kind, available, model, detail
        case signedIn = "signed_in"
    }
}

public struct LinkStatus: Codable, Hashable, Sendable {
    public struct Mac: Codable, Hashable, Sendable {
        public var id: String
        public var name: String
    }

    public struct Permissions: Codable, Hashable, Sendable {
        public var accessibility: Bool
        public var screenRecording: Bool
        public var inputMonitoring: Bool

        enum CodingKeys: String, CodingKey {
            case accessibility
            case screenRecording = "screen_recording", inputMonitoring = "input_monitoring"
        }
    }

    public struct RunningTask: Codable, Hashable, Sendable {
        public var taskID: String
        public var threadID: String

        enum CodingKeys: String, CodingKey {
            case taskID = "task_id", threadID = "thread_id"
        }
    }

    public var mac: Mac
    public var version: String
    public var permissions: Permissions
    public var planner: LinkPlannerStatus
    public var busy: Bool
    public var runningTask: RunningTask?
    /// Messages waiting for their turn, across threads.
    public var queued: Int

    enum CodingKeys: String, CodingKey {
        case mac, version, permissions, planner, busy, queued
        case runningTask = "running_task"
    }
}

/// A change phones should see, as the coordinator tells its observer (Hench Cloud), in order.
public enum LinkChange: Sendable {
    /// An event was added or sent again; `thread` is its thread's summary after it.
    case event(threadID: String, event: LinkEvent, thread: LinkThreadSummary)
    case threadDeleted(String)
    case status(LinkStatus)
    /// A picture of the window a task works in, while a phone watches through iCloud.
    case frame(LinkFrame)
}

/// One picture of the live view: the `frame` push's fields, with the JPEG as bytes.
public struct LinkFrame: Sendable, Equatable {
    public var taskID: String
    public var app: String
    public var window: String
    public var width: Int
    public var height: Int
    public var seq: Int
    public var at: Int64
    public var jpeg: Data

    public init(taskID: String, app: String, window: String, width: Int, height: Int, seq: Int, at: Int64, jpeg: Data) {
        self.taskID = taskID; self.app = app; self.window = window; self.width = width; self.height = height; self.seq = seq
        self.at = at; self.jpeg = jpeg
    }
}

/// Encoding for the wire.
enum LinkWire {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    /// A Codable value as a Foundation JSON object, to nest in a message.
    static func object<T: Encodable>(_ value: T) -> Any {
        guard let data = try? encoder.encode(value), let object = try? JSONSerialization.jsonObject(with: data) else { return NSNull() }
        return object
    }

    static func data(_ message: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: message, options: [])
    }
}
