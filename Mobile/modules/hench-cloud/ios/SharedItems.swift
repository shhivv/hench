import Foundation

/// What the app and its share extension (`HenchShare`) keep in their app group: the Mac shares go to, and shares that
/// wait for the app to send them (docs/hench-cloud.md, "Sharing to Hench").
enum SharedItems {
  static let group = "group.com.getaero.app.mobile"

  private static var defaults: UserDefaults? { UserDefaults(suiteName: group) }

  private static var waiting: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("Shared", isDirectory: true)
  }

  /// The Mac to send shares to, or none (not set up, or the demo).
  static func setTarget(mac: String?, device: String?, name: String?, cloud: Bool) {
    guard let defaults else { return }
    if let mac, let device, !mac.isEmpty, !device.isEmpty {
      defaults.set(mac, forKey: "share.mac")
      defaults.set(device, forKey: "share.device")
      defaults.set(name ?? "your computer", forKey: "share.name")
      defaults.set(cloud, forKey: "share.cloud")
    } else {
      for key in ["share.mac", "share.device", "share.name", "share.cloud"] { defaults.removeObject(forKey: key) }
    }
  }

  /// Whether `mac` is the one set up, and takes iPhones through iCloud (so a Lock Screen button can answer it).
  static func reachesThroughCloud(mac: String) -> Bool {
    guard let defaults else { return false }
    return defaults.string(forKey: "share.mac") == mac && defaults.bool(forKey: "share.cloud")
  }

  /// Shares waiting for the app, oldest first: `{id, text, photos: [file path], at}`.
  static func items() -> [[String: Any]] {
    guard let waiting, let folders = try? FileManager.default.contentsOfDirectory(at: waiting, includingPropertiesForKeys: nil)
    else { return [] }
    var items: [[String: Any]] = []
    for folder in folders {
      guard let data = try? Data(contentsOf: folder.appendingPathComponent("item.json")),
        let item = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { continue }
      let photos = (item["photos"] as? [String] ?? []).map { folder.appendingPathComponent($0).path }
      items.append(["id": folder.lastPathComponent, "text": item["text"] as? String ?? "", "photos": photos,
                    "at": item["at"] as? Double ?? 0])
    }
    return items.sorted { ($0["at"] as? Double ?? 0) < ($1["at"] as? Double ?? 0) }
  }

  /// Forgets a share once the app has taken it.
  static func remove(_ id: String) {
    guard let waiting, !id.isEmpty, !id.contains("/"), !id.contains("..") else { return }
    try? FileManager.default.removeItem(at: waiting.appendingPathComponent(id, isDirectory: true))
  }
}
