import Foundation

// The types of docs/aero-link.md, as they go over the wire (snake_case, times in milliseconds since 1970).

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

/// One entry of a thread. Kinds: user, assistant, step, approval, task, notice; each uses its own fields. An event
/// sent again with the same id replaces the earlier one.
public struct LinkEvent: Codable, Hashable, Sendable {
    public var id: String
    public var seq: Int = 0
    public var at: Int64
    public var taskID: String?
    public var kind: String

    // user, assistant, notice
    public var text: String?
    public var streaming: Bool?
    // step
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
        case id, seq, at, kind, text, streaming, tool, title, detail, app, status, error, risks, image, summary, level, action
        case taskID = "task_id", windowID = "window_id", elapsedMs = "elapsed_ms", approvalID = "approval_id",
             expiresAt = "expires_at", startedAt = "started_at", endedAt = "ended_at"
    }

    static func user(_ text: String, taskID: String) -> LinkEvent {
        var event = LinkEvent(id: "\(taskID)-request", kind: "user", taskID: taskID)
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

    enum CodingKeys: String, CodingKey {
        case id, title, status, preview
        case createdAt = "created_at", updatedAt = "updated_at"
    }
}

/// A conversation with the planner: its events, and the Claude session that follow-ups resume.
public struct LinkThread: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var createdAt: Int64
    public var updatedAt: Int64
    public var status: String
    public var preview: String
    public var events: [LinkEvent]
    /// The Claude Code session id, so a follow-up continues the same conversation. Never sent to phones.
    public var plannerSession: String?
    /// The next `seq` to give an event.
    public var nextSeq: Int

    public init(id: String = UUID().uuidString, title: String, now: Int64 = LinkClock.nowMs()) {
        self.id = id; self.title = title; createdAt = now; updatedAt = now; status = "idle"; preview = ""
        events = []; plannerSession = nil; nextSeq = 1
    }

    public var summary: LinkThreadSummary {
        LinkThreadSummary(id: id, title: title, createdAt: createdAt, updatedAt: updatedAt, status: status, preview: preview)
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
        if event.kind == "user", let text = event.text, preview.isEmpty { preview = String(text.prefix(140)) }
        return event
    }

    public func event(_ id: String) -> LinkEvent? { events.first { $0.id == id } }

    /// What phones get: everything but the planner's session id.
    var wire: [String: Any] {
        [
            "id": id, "title": title, "created_at": createdAt, "updated_at": updatedAt, "status": status, "preview": preview,
            "events": events.map { LinkWire.object($0) },
        ]
    }

    enum CodingKeys: String, CodingKey {
        case id, title, status, preview, events
        case createdAt = "created_at", updatedAt = "updated_at", plannerSession = "planner_session", nextSeq = "next_seq"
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

    enum CodingKeys: String, CodingKey {
        case mac, version, permissions, planner, busy
        case runningTask = "running_task"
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
