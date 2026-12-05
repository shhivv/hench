import CloudKit
import ExpoModulesCore

/// Hench Cloud for JS (docs/hench-cloud.md): the iCloud account, the synced copy of the `Hench` zone and its changes,
/// the records the phone writes, and notifications.
public class HenchCloudModule: Module {
  private var accountObserver: NSObjectProtocol?

  public func definition() -> ModuleDefinition {
    Name("HenchCloud")

    Events("onChanges", "onReset", "onCommandFailed", "onAccountChange", "onOpenNotification")

    OnCreate { [weak self] in
      let emit: (String, [String: Any]) -> Void = { [weak self] name, body in self?.sendEvent(name, body) }
      CloudSync.shared.emit = emit
      CloudNotifications.shared.emit = emit
      self?.accountObserver = NotificationCenter.default.addObserver(
        forName: .CKAccountChanged, object: nil, queue: nil
      ) { [weak self] _ in
        Task { self?.sendEvent("onAccountChange", ["status": await Self.accountStatus()]) }
      }
    }

    OnDestroy {
      CloudSync.shared.emit = nil
      CloudNotifications.shared.emit = nil
      if let accountObserver = self.accountObserver { NotificationCenter.default.removeObserver(accountObserver) }
    }

    /// `available`, `noAccount`, `restricted`, `temporarilyUnavailable` or `couldNotDetermine`.
    AsyncFunction("accountStatus") { () async -> String in
      await Self.accountStatus()
    }

    AsyncFunction("start") { () throws in
      try CloudSync.shared.start()
    }

    Function("stop") {
      CloudSync.shared.stop()
    }

    /// The `Mac` records in the copy.
    AsyncFunction("macs") { () throws -> [[String: Any]] in
      try CloudSync.shared.store().records(mac: nil, type: "Mac")
    }

    /// Every record in the copy of one Mac (with all `Mac` records), or of every Mac.
    AsyncFunction("records") { (mac: String?) throws -> [[String: Any]] in
      try CloudSync.shared.store().records(mac: mac)
    }

    AsyncFunction("fetchNow") { () async throws in
      try await CloudSync.shared.fetchNow()
    }

    AsyncFunction("saveCommand") { (mac: String, device: String, uuid: String, json: String) async throws in
      try await CloudSync.shared.saveCommand(mac: mac, device: device, uuid: uuid, json: json)
    }

    /// A `sign_in.respond` command: like `saveCommand`, but held in memory only until it's sent.
    AsyncFunction("sendSignIn") { (mac: String, device: String, uuid: String, json: String) async throws in
      try await CloudSync.shared.sendSignIn(mac: mac, device: device, uuid: uuid, json: json)
    }

    AsyncFunction("cancelCommand") { (name: String) async throws in
      try await CloudSync.shared.cancelCommand(name: name)
    }

    AsyncFunction("deleteReply") { (name: String) throws in
      try CloudSync.shared.deleteReply(name: name)
    }

    AsyncFunction("forget") { (name: String) throws in
      try CloudSync.shared.forget(name: name)
    }

    AsyncFunction("saveDevice") { (id: String, info: String) async throws in
      try await CloudSync.shared.saveDevice(id: id, info: info)
    }

    /// `granted`, `denied` or `undetermined`.
    AsyncFunction("notificationStatus") { () async -> String in
      await CloudNotifications.shared.status()
    }

    AsyncFunction("requestNotifications") { () async -> String in
      await CloudNotifications.shared.request()
    }

    AsyncFunction("subscribeToAlerts") { () async throws in
      try await CloudNotifications.shared.subscribe()
    }

    Function("setVisibleThread") { (thread: String?) in
      CloudNotifications.shared.setVisibleThread(thread)
    }

    /// The notification whose tap opened the app, once.
    Function("takeOpenedNotification") { () -> [String: Any]? in
      CloudNotifications.shared.takeOpened()
    }

    /// The Mac the share extension sends to (none: `mac` nil), and whether iCloud reaches it.
    Function("setShareTarget") { (mac: String?, device: String?, name: String?, cloud: Bool) in
      SharedItems.setTarget(mac: mac, device: device, name: name, cloud: cloud)
    }

    /// Shares waiting for the app to send them, oldest first.
    Function("sharedItems") { () -> [[String: Any]] in
      SharedItems.items()
    }

    Function("removeShared") { (id: String) in
      SharedItems.remove(id)
    }

    /// Main-thread events for the Live Activity (`LiveWork`): pushed now with the app in front (`live`), or read again.
    Function("liveEvents") { (mac: String, json: String, live: Bool) in
      guard let data = json.data(using: .utf8),
        let events = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
      else { return }
      LiveWork.shared.apply(events, mac: mac, live: live)
    }

    /// Ends every Live Activity: Hench was forgotten.
    Function("endLiveWork") {
      LiveWork.shared.endAll()
    }

    /// The task running on the computer now, from its status (`nil`: none): other tasks' Live Activities end.
    Function("settleLiveWork") { (running: String?) in
      LiveWork.shared.settle(running: running)
    }
  }

  static func accountStatus() async -> String {
    do {
      switch try await CloudSync.shared.container.accountStatus() {
      case .available: return "available"
      case .noAccount: return "noAccount"
      case .restricted: return "restricted"
      case .temporarilyUnavailable: return "temporarilyUnavailable"
      default: return "couldNotDetermine"
      }
    } catch {
      return "couldNotDetermine"
    }
  }
}

final class CloudNotStartedException: Exception, @unchecked Sendable {
  override var reason: String { "Hench Cloud hasn't started." }
}
