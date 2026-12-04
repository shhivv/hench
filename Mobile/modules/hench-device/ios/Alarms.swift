import AlarmKit
import ExpoModulesCore
import Foundation
import SwiftUI

/// Timers and alarms through AlarmKit (iOS 26), which ring like the Clock app's: over the Lock Screen, through Focus
/// and silent mode. AlarmKit keeps no label or kind with an alarm, so what Hench set is kept here too, by id.
enum Alarms {
  /// `authorized`, `denied`, `notDetermined`, or `unsupported` before iOS 26.
  static func authorization() -> String {
    guard #available(iOS 26.0, *) else { return "unsupported" }
    switch AlarmManager.shared.authorizationState {
    case .authorized: return "authorized"
    case .denied: return "denied"
    case .notDetermined: return "notDetermined"
    @unknown default: return "notDetermined"
    }
  }

  /// Apple's prompt (iOS asks once and remembers the answer).
  static func request() async -> String {
    guard #available(iOS 26.0, *) else { return "unsupported" }
    _ = try? await AlarmManager.shared.requestAuthorization()
    return authorization()
  }
}

/// Hench's metadata on an alarm, for its countdown on the Lock Screen.
@available(iOS 26.0, *)
struct HenchAlarm: AlarmMetadata {
  var kind: String
  var label: String?
}

@available(iOS 26.0, *)
enum AlarmKitAlarms {
  /// Hench's blue.
  static let tint = Color(red: 0.204, green: 0.38, blue: 0.878)
  /// How long "Snooze" puts an alarm off, as in the Clock app.
  static let snooze: TimeInterval = 9 * 60

  /// A countdown of `seconds` that rings at the end, with Repeat to start it again.
  static func setTimer(seconds: TimeInterval, label: String?) async throws -> [String: Any] {
    let title = label ?? "Timer"
    let presentation = AlarmPresentation(
      alert: alert(title: title, secondary: AlarmButton(text: "Repeat", textColor: .white, systemImageName: "repeat")),
      countdown: .init(
        title: LocalizedStringResource(stringLiteral: title),
        pauseButton: AlarmButton(text: "Pause", textColor: tint, systemImageName: "pause.fill")),
      paused: .init(
        title: "Paused", resumeButton: AlarmButton(text: "Resume", textColor: tint, systemImageName: "play.fill")))
    let attributes = AlarmAttributes(
      presentation: presentation, metadata: HenchAlarm(kind: "timer", label: label), tintColor: tint)
    let configuration = AlarmManager.AlarmConfiguration<HenchAlarm>(
      countdownDuration: .init(preAlert: seconds, postAlert: seconds), attributes: attributes)
    let id = UUID()
    let started = Date()
    try await schedule(id: id, configuration)
    SavedAlarms.put(id, SavedAlarm(kind: "timer", label: label, seconds: seconds, startedAt: started))
    var result: [String: Any] = [
      "id": key(id), "kind": "timer", "seconds": seconds, "ends_at": ms(started.addingTimeInterval(seconds)),
      "state": "countdown",
    ]
    if let label { result["label"] = label }
    return result
  }

  /// An alarm at `hour`:`minute`: on `weekdays` (1 = Sunday … 7 = Saturday) every week, or once, on `date` when given
  /// (otherwise the next time it's that time). Snooze puts it off nine minutes.
  static func setAlarm(hour: Int, minute: Int, date: Date?, weekdays: [Int], label: String?) async throws -> [String: Any] {
    let time = Alarm.Schedule.Relative.Time(hour: hour, minute: minute)
    let when: Alarm.Schedule
    if !weekdays.isEmpty {
      when = .relative(.init(time: time, repeats: .weekly(weekdays.compactMap(weekday))))
    } else if let date {
      when = .fixed(date)
    } else {
      when = .relative(.init(time: time, repeats: .never))
    }
    let title = label ?? "Alarm"
    let presentation = AlarmPresentation(
      alert: alert(title: title, secondary: AlarmButton(text: "Snooze", textColor: .white, systemImageName: "zzz")),
      countdown: .init(title: LocalizedStringResource(stringLiteral: title)))
    let attributes = AlarmAttributes(
      presentation: presentation, metadata: HenchAlarm(kind: "alarm", label: label), tintColor: tint)
    let configuration = AlarmManager.AlarmConfiguration<HenchAlarm>(
      countdownDuration: .init(preAlert: nil, postAlert: snooze), schedule: when, attributes: attributes)
    let id = UUID()
    try await schedule(id: id, configuration)
    let saved = SavedAlarm(
      kind: "alarm", label: label, hour: hour, minute: minute, weekdays: weekdays.isEmpty ? nil : weekdays,
      date: weekdays.isEmpty ? date : nil)
    SavedAlarms.put(id, saved)
    return describe(id: id, state: "scheduled", saved: saved)
  }

  /// Every timer and alarm Hench set that is still there.
  static func list() throws -> [[String: Any]] {
    let alarms = try AlarmManager.shared.alarms
    let saved = SavedAlarms.all()
    // Rung and stopped, or cancelled elsewhere: forgotten here too.
    SavedAlarms.keep(Set(alarms.map { key($0.id) }))
    return alarms.map { alarm in
      let known = saved[key(alarm.id)] ?? SavedAlarm(kind: alarm.schedule == nil ? "timer" : "alarm")
      return describe(id: alarm.id, state: state(alarm.state), saved: known)
    }
  }

  /// Cancels a timer or alarm. False when there's none with that id.
  static func cancel(id: String) throws -> Bool {
    guard let uuid = UUID(uuidString: id), try AlarmManager.shared.alarms.contains(where: { $0.id == uuid }) else {
      return false
    }
    try AlarmManager.shared.cancel(id: uuid)
    SavedAlarms.remove(uuid)
    return true
  }

  // MARK: Helpers

  private static func schedule(id: UUID, _ configuration: AlarmManager.AlarmConfiguration<HenchAlarm>) async throws {
    do {
      _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
    } catch AlarmManager.AlarmError.maximumLimitReached {
      throw DeviceException("limit", "This iPhone has as many alarms as it can hold.")
    } catch {
      if AlarmManager.shared.authorizationState != .authorized {
        throw DeviceException("denied", "Hench isn't allowed to set timers and alarms.")
      }
      throw DeviceException("failed", error.localizedDescription)
    }
  }

  /// The alert when it rings: Stop, and a second button that counts down again (Repeat for a timer, Snooze for an
  /// alarm). iOS 26.1 always adds Stop itself.
  private static func alert(title: String, secondary: AlarmButton) -> AlarmPresentation.Alert {
    let text = LocalizedStringResource(stringLiteral: title)
    if #available(iOS 26.1, *) {
      return .init(title: text, secondaryButton: secondary, secondaryButtonBehavior: .countdown)
    }
    return .init(
      title: text, stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle"),
      secondaryButton: secondary, secondaryButtonBehavior: .countdown)
  }

  private static func describe(id: UUID, state: String, saved: SavedAlarm) -> [String: Any] {
    var result: [String: Any] = ["id": key(id), "kind": saved.kind, "state": state]
    if let label = saved.label { result["label"] = label }
    if let seconds = saved.seconds { result["seconds"] = seconds }
    if saved.kind == "timer", state == "countdown", let seconds = saved.seconds, let started = saved.startedAt {
      let ends = started.addingTimeInterval(seconds)
      if ends > Date() { result["ends_at"] = ms(ends) }
    }
    if let hour = saved.hour, let minute = saved.minute {
      result["time"] = String(format: "%02d:%02d", hour, minute)
      if let next = nextFire(hour: hour, minute: minute, weekdays: saved.weekdays ?? [], date: saved.date) {
        result["fires_at"] = ms(next)
      }
    }
    if let weekdays = saved.weekdays, !weekdays.isEmpty { result["repeats"] = weekdays }
    return result
  }

  static func nextFire(hour: Int, minute: Int, weekdays: [Int], date: Date?) -> Date? {
    if let date, weekdays.isEmpty { return date }
    let calendar = Calendar.current
    let now = Date()
    if weekdays.isEmpty {
      return calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
    }
    return weekdays.compactMap {
      calendar.nextDate(
        after: now, matching: DateComponents(hour: hour, minute: minute, weekday: $0), matchingPolicy: .nextTime)
    }.min()
  }

  private static func weekday(_ number: Int) -> Locale.Weekday? {
    let days: [Locale.Weekday] = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]
    return (1...7).contains(number) ? days[number - 1] : nil
  }

  private static func state(_ state: Alarm.State) -> String {
    switch state {
    case .scheduled: return "scheduled"
    case .countdown: return "countdown"
    case .paused: return "paused"
    case .alerting: return "alerting"
    @unknown default: return "scheduled"
    }
  }

  private static func key(_ id: UUID) -> String { id.uuidString.lowercased() }
}

/// What Hench set, by alarm id.
struct SavedAlarm: Codable {
  var kind: String
  var label: String?
  /// A timer's length, and when it started.
  var seconds: Double?
  var startedAt: Date?
  /// An alarm's time, its weekdays (1 = Sunday … 7 = Saturday) or the one day it rings.
  var hour: Int?
  var minute: Int?
  var weekdays: [Int]?
  var date: Date?
}

enum SavedAlarms {
  private static let key = "HenchDevice.alarms"

  static func all() -> [String: SavedAlarm] {
    EarlierName.adopt(key)
    guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
    return (try? JSONDecoder().decode([String: SavedAlarm].self, from: data)) ?? [:]
  }

  static func put(_ id: UUID, _ saved: SavedAlarm) {
    var list = all()
    list[id.uuidString.lowercased()] = saved
    write(list)
  }

  static func remove(_ id: UUID) {
    var list = all()
    list[id.uuidString.lowercased()] = nil
    write(list)
  }

  static func keep(_ ids: Set<String>) {
    let list = all()
    let kept = list.filter { ids.contains($0.key) }
    if kept.count != list.count { write(kept) }
  }

  private static func write(_ list: [String: SavedAlarm]) {
    if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
  }
}

func ms(_ date: Date) -> Double {
  (date.timeIntervalSince1970 * 1000).rounded()
}

/// An error JS reads by its `code`: `unsupported`, `invalid`, `denied`, `limit`, `timeout`, `unavailable`, `failed`.
func DeviceException(_ code: String, _ message: String) -> Exception {
  Exception(name: "HenchDeviceError", description: message, code: code)
}
