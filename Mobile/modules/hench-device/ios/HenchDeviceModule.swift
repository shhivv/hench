import ExpoModulesCore
import UIKit

/// What Hench can do on this iPhone when the Mac asks (docs/hench-device.md): timers and alarms (AlarmKit, iOS 26), the
/// location (Core Location), and opening a link. Each says whether Hench may use it, and can ask.
public class HenchDeviceModule: Module {
  /// Capabilities Hench needed while it couldn't ask (the app wasn't in front): it asks the next time it opens.
  private static let wantedKey = "HenchDevice.wanted"

  public func definition() -> ModuleDefinition {
    Name("HenchDevice")

    // MARK: Timers and alarms

    AsyncFunction("alarmsAuthorization") { () -> String in
      Alarms.authorization()
    }

    AsyncFunction("requestAlarms") { () async -> String in
      await Alarms.request()
    }

    AsyncFunction("setTimer") { (seconds: Double, label: String?) async throws -> [String: Any] in
      guard #available(iOS 26.0, *) else { throw Self.unsupported }
      guard seconds > 0 else { throw DeviceException("invalid", "A timer needs a length.") }
      return try await AlarmKitAlarms.setTimer(seconds: seconds, label: label)
    }

    AsyncFunction("setAlarm") {
      (hour: Int, minute: Int, date: Double?, weekdays: [Int], label: String?) async throws -> [String: Any] in
      guard #available(iOS 26.0, *) else { throw Self.unsupported }
      guard (0...23).contains(hour), (0...59).contains(minute) else {
        throw DeviceException("invalid", "That isn't a time of day.")
      }
      let day = date.map { Date(timeIntervalSince1970: $0 / 1000) }
      return try await AlarmKitAlarms.setAlarm(hour: hour, minute: minute, date: day, weekdays: weekdays, label: label)
    }

    AsyncFunction("alarms") { () throws -> [[String: Any]] in
      guard #available(iOS 26.0, *) else { throw Self.unsupported }
      return try AlarmKitAlarms.list()
    }

    AsyncFunction("cancelAlarm") { (id: String) throws -> Bool in
      guard #available(iOS 26.0, *) else { throw Self.unsupported }
      return try AlarmKitAlarms.cancel(id: id)
    }

    // MARK: Location

    AsyncFunction("locationAuthorization") { () async -> String in
      await MainActor.run { Location.shared.authorization() }
    }

    AsyncFunction("requestLocation") { () async -> String in
      await Location.shared.request()
    }

    AsyncFunction("currentLocation") { (timeoutMs: Double) async throws -> [String: Any] in
      try await Location.shared.current(timeout: max(1, timeoutMs / 1000))
    }

    // MARK: Opening things

    AsyncFunction("canOpenURL") { (url: String) async -> Bool in
      guard let target = URL(string: url) else { return false }
      return await MainActor.run { UIApplication.shared.canOpenURL(target) }
    }

    AsyncFunction("openURL") { (url: String) async -> Bool in
      guard let target = URL(string: url) else { return false }
      return await UIApplication.shared.open(target)
    }

    /// Hench's page in Settings, where the person turns what it may use on and off.
    AsyncFunction("openSettings") { () async -> Bool in
      guard let target = URL(string: UIApplication.openSettingsURLString) else { return false }
      return await UIApplication.shared.open(target)
    }

    // MARK: Asking next time

    Function("wanted") { () -> [String] in
      EarlierName.adopt(Self.wantedKey)
      return UserDefaults.standard.stringArray(forKey: Self.wantedKey) ?? []
    }

    Function("setWanted") { (list: [String]) in
      UserDefaults.standard.set(list, forKey: Self.wantedKey)
    }
  }

  private static var unsupported: Exception {
    DeviceException("unsupported", "Timers and alarms from Hench need iOS 26 or later.")
  }
}

/// Settings earlier versions kept under the app's name before Hench (`AeroDevice.alarms`), moved to Hench's key once.
enum EarlierName {
  static func adopt(_ key: String, defaults: UserDefaults = .standard) {
    let earlier = key.replacingOccurrences(of: "HenchDevice.", with: "AeroDevice.")
    guard earlier != key, defaults.object(forKey: key) == nil, let value = defaults.object(forKey: earlier) else { return }
    defaults.set(value, forKey: key)
    defaults.removeObject(forKey: earlier)
  }
}
