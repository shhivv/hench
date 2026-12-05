import ActivityKit
import Foundation

/// Work on the Mac as a Live Activity (docs/hench-cloud.md, "Live Activity"): what they asked, the step Hench is on,
/// and an approval it waits for, on the Lock Screen and in the Dynamic Island. It reads the main thread's events: from
/// JS while the app is in front (`live`: only then can one start, at the first step on the computer), and from iCloud
/// as they're fetched, in the background too (those only change one that's showing). The task's end ends it.
///
/// The same type as the widget's (plugins/hench-live/HenchWorkAttributes.swift): that is how the system matches them.
struct HenchWorkAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    /// running, waiting (for them, or for the computer to unlock), done, failed or stopped.
    var status: String
    /// The step Hench is on, or how it ended.
    var line: String
    var app: String?
    /// Steps on the computer so far.
    var steps: Int
    var approval: Approval?
  }

  struct Approval: Codable, Hashable {
    var id: String
    var title: String
    var detail: String?
    /// A purchase or deletion: answered in the app, with Face ID. Otherwise it can be answered from the Lock Screen.
    var inApp: Bool
  }

  var task: String
  /// What they asked.
  var title: String
  var mac: String
  var startedAt: Date
  /// The Mac is reached through iCloud, so the Lock Screen's buttons can answer it (otherwise: open Hench).
  var cloud: Bool
}

final class LiveWork: @unchecked Sendable {
  static let shared = LiveWork()

  /// Tools whose steps the chat keeps quiet (Mobile/src/link/protocol.ts, QUIET_TOOLS).
  private static let quietTools: Set<String> = [
    "follow_up", "morning_brief", "reminders_create", "iphone_timer", "iphone_alarm", "iphone_location", "iphone_open", "maps_search",
    "maps_directions", "weather",
  ]

  private let lock = NSLock()
  /// What they asked, by task.
  private var asked: [String: String] = [:]
  /// Hench's last words, by task.
  private var words: [String: String] = [:]
  private var states: [String: HenchWorkAttributes.ContentState] = [:]
  private var stepsSeen: [String: Set<String>] = [:]
  private var ended: Set<String> = []

  private var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

  /// Events of the main thread, as JSON objects. `live`: pushed now, with the app in front.
  func apply(_ events: [[String: Any]], mac: String, live: Bool) {
    for event in events { apply(event, mac: mac, live: live) }
  }

  private func apply(_ event: [String: Any], mac: String, live: Bool) {
    guard let kind = event["kind"] as? String, let task = event["task_id"] as? String, !task.isEmpty else { return }
    lock.lock()
    defer { lock.unlock() }
    switch kind {
    case "user":
      if asked[task] == nil, let text = event["text"] as? String, !text.isEmpty { asked[task] = text }
    case "assistant":
      if event["streaming"] as? Bool != true, let text = event["text"] as? String, !text.isEmpty { words[task] = text }
    case "step":
      guard let tool = event["tool"] as? String, !Self.quietTools.contains(tool),
        let title = event["title"] as? String, let id = event["id"] as? String
      else { return }
      let app = (event["app"] as? [String: Any])?["name"] as? String
      var state = current(task)
      if state == nil {
        // Only work on the computer, starting now, with the app in front, shows one.
        let at = (event["at"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? .distantPast
        guard live, app != nil, event["status"] as? String == "running", !ended.contains(task),
          Date().timeIntervalSince(at) < 120, enabled
        else { return }
        state = HenchWorkAttributes.ContentState(status: "running", line: title, app: app, steps: 0, approval: nil)
        // Not shown (not allowed, or iOS said no): nothing is kept, so the next step tries again.
        guard start(task: task, mac: mac, state: state!) else { return }
      }
      guard var state else { return }
      if app != nil, stepsSeen[task, default: []].insert(id).inserted { state.steps += 1 }
      if event["status"] as? String == "running" || state.approval == nil {
        state.line = title
        if let app { state.app = app }
      }
      update(task, state)
    case "approval":
      guard var state = current(task), let id = event["approval_id"] as? String else { return }
      switch event["status"] as? String {
      case "pending":
        let risks = event["risks"] as? [String] ?? []
        state.approval = .init(id: id, title: event["title"] as? String ?? "Allow this?", detail: event["detail"] as? String,
                               inApp: risks.contains("purchase") || risks.contains("delete"))
        state.status = "waiting"
      case let answer:
        guard state.approval?.id == id else { return }
        state.approval = nil
        state.status = "running"
        state.line = answer == "approved" ? "Allowed" : answer == "denied" ? "You didn’t allow it" : "No answer in time"
      }
      update(task, state)
    case "task":
      guard var state = current(task) else {
        if let status = event["status"] as? String, ["done", "failed", "stopped"].contains(status) { ended.insert(task) }
        return
      }
      let status = event["status"] as? String ?? "running"
      switch status {
      case "done", "failed", "stopped":
        state.status = status
        state.approval = nil
        let summary = (event["summary"] as? String) ?? (status == "failed" ? event["error"] as? String : nil)
        state.line = words[task] ?? summary ?? (status == "done" ? "Done" : status == "stopped" ? "Stopped" : "Couldn’t finish")
        end(task, state)
      case "waiting":
        state.status = "waiting"
        state.line = "Waiting for your computer to unlock"
        update(task, state)
      default:
        if state.approval == nil { state.status = "running" }
        update(task, state)
      }
    default:
      return
    }
  }

  /// What runs on the computer now (`nil`: nothing), as the Mac's status says: another task's activity is over,
  /// though its end wasn't heard (the app was away), and goes. One just started is left a moment, as the status may
  /// not know of it yet.
  func settle(running: String?) {
    lock.lock()
    defer { lock.unlock() }
    for activity in Activity<HenchWorkAttributes>.activities
    where Self.showing(activity) && activity.attributes.task != running
      && Date().timeIntervalSince(activity.attributes.startedAt) > 30 {
      states[activity.attributes.task] = nil
      ended.insert(activity.attributes.task)
      Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }
  }

  /// Ends every one: Hench was forgotten, or another Mac set up.
  func endAll() {
    lock.lock()
    states = [:]
    lock.unlock()
    Task {
      for activity in Activity<HenchWorkAttributes>.activities {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
    }
  }

  // MARK: Activities

  /// Still showing as work: running, or out of date (no news for a while) but not ended.
  private static func showing(_ activity: Activity<HenchWorkAttributes>) -> Bool {
    activity.activityState == .active || activity.activityState == .stale
  }

  private func activity(_ task: String) -> Activity<HenchWorkAttributes>? {
    Activity<HenchWorkAttributes>.activities.first { $0.attributes.task == task && Self.showing($0) }
  }

  /// The state shown for a task: kept here, or read back from the activity (after the app was relaunched).
  private func current(_ task: String) -> HenchWorkAttributes.ContentState? {
    if let state = states[task] { return state }
    guard let activity = activity(task) else { return nil }
    states[task] = activity.content.state
    return activity.content.state
  }

  /// Shows one for `task`. Returns whether iOS took it.
  @discardableResult
  private func start(task: String, mac: String, state: HenchWorkAttributes.ContentState) -> Bool {
    // One at a time, as the computer works on one task at a time: any other (ended a moment ago, or whose end
    // wasn't heard) gives way at once.
    for other in Activity<HenchWorkAttributes>.activities where other.attributes.task != task {
      states[other.attributes.task] = nil
      Task { await other.end(nil, dismissalPolicy: .immediate) }
    }
    let attributes = HenchWorkAttributes(task: task, title: asked[task] ?? "Working on it", mac: mac, startedAt: Date(),
                                         cloud: SharedItems.reachesThroughCloud(mac: mac))
    do {
      _ = try Activity.request(attributes: attributes, content: content(state), pushType: nil)
      states[task] = state
      return true
    } catch {
      // Not allowed, or the app isn't in front: the conversation still shows it.
      return false
    }
  }

  private func update(_ task: String, _ state: HenchWorkAttributes.ContentState) {
    guard states[task] != state || states[task] == nil else { return }
    states[task] = state
    guard let activity = activity(task) else { return }
    let content = content(state)
    Task { await activity.update(content) }
  }

  private func end(_ task: String, _ state: HenchWorkAttributes.ContentState) {
    states[task] = nil
    stepsSeen[task] = nil
    asked[task] = nil
    words[task] = nil
    ended.insert(task)
    guard let activity = activity(task) else { return }
    let content = ActivityContent(state: state, staleDate: nil)
    // How it ended stays two minutes on the Lock Screen, then goes.
    Task { await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(2 * 60))) }
  }

  /// Shown as out of date if nothing new comes for a while (the app suspended, and iCloud quiet).
  private func content(_ state: HenchWorkAttributes.ContentState) -> ActivityContent<HenchWorkAttributes.ContentState> {
    ActivityContent(state: state, staleDate: Date().addingTimeInterval(15 * 60))
  }
}
