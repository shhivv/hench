import CloudKit
import ExpoModulesCore
import UIKit
import UserNotifications

/// Notifications from Hench: the `Alert` subscription, permission, and what happens when one arrives or is tapped. The
/// notification service extension (plugins/hench-notifications) puts the real words in; this side decides whether to
/// show one while the app is in front (not for the thread on screen) and where a tap goes.
final class CloudNotifications: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
  static let shared = CloudNotifications()
  static let subscriptionID = "hench-alerts"

  /// Receives `onOpenNotification`.
  var emit: ((String, [String: Any]) -> Void)? {
    didSet { flushOpened() }
  }

  private let lock = NSLock()
  /// The thread on screen while the app is in front, if any.
  private var visibleThread: String?
  /// A tap that came before JS was listening (the app was launched by it).
  private var opened: [String: Any]?

  func setVisibleThread(_ thread: String?) {
    lock.lock()
    visibleThread = thread
    lock.unlock()
  }

  func takeOpened() -> [String: Any]? {
    lock.lock()
    defer { lock.unlock() }
    let value = opened
    opened = nil
    return value
  }

  // MARK: Permission and registration

  func status() async -> String {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    switch settings.authorizationStatus {
    case .authorized, .provisional, .ephemeral: return "granted"
    case .denied: return "denied"
    default: return "undetermined"
    }
  }

  /// Asks to show notifications (once; iOS remembers the answer) and registers for them when allowed.
  func request() async -> String {
    let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    if granted { await register() }
    return await status()
  }

  @MainActor
  func register() {
    UIApplication.shared.registerForRemoteNotifications()
  }

  /// The subscription that makes a new `Alert` a notification: no words of its own ("New message"); the extension
  /// fetches and decrypts the real ones. `thread` is a plain field, sent along so the app knows where it belongs.
  func subscribe() async throws {
    let subscription = CKQuerySubscription(
      recordType: "Alert", predicate: NSPredicate(value: true), subscriptionID: Self.subscriptionID,
      options: [.firesOnRecordCreation])
    subscription.zoneID = CloudSync.zoneID
    let info = CKSubscription.NotificationInfo()
    info.title = "Hench"
    info.alertBody = "New message"
    info.soundName = "default"
    info.shouldSendMutableContent = true
    info.desiredKeys = ["thread"]
    subscription.notificationInfo = info
    _ = try await CloudSync.shared.container.privateCloudDatabase.modifySubscriptions(saving: [subscription], deleting: [])
  }

  // MARK: UNUserNotificationCenterDelegate

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let userInfo = notification.request.content.userInfo
    guard Self.isHench(userInfo) else {
      completionHandler([.banner, .list, .sound])
      return
    }
    // Something new: fetch it now rather than at the next poll.
    if CloudSync.shared.isStarted { CloudSync.shared.fetchSoon() }
    lock.lock()
    let visible = visibleThread
    lock.unlock()
    if let visible, Self.thread(of: userInfo) == visible {
      completionHandler([])
    } else {
      completionHandler([.banner, .list, .sound])
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let userInfo = response.notification.request.content.userInfo
    if Self.isHench(userInfo) {
      var body: [String: Any] = [:]
      if let thread = Self.thread(of: userInfo) { body["thread"] = thread }
      if let event = (userInfo["hench"] as? [String: Any])?["event"] as? String { body["event"] = event }
      lock.lock()
      opened = body
      lock.unlock()
      flushOpened()
    }
    completionHandler()
  }

  private func flushOpened() {
    guard let emit, let body = takeOpened() else { return }
    emit("onOpenNotification", body)
  }

  /// The extension's `hench` info, or the subscription's push.
  static func isHench(_ userInfo: [AnyHashable: Any]) -> Bool {
    if userInfo["hench"] != nil { return true }
    guard let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) else { return false }
    return notification.subscriptionID == subscriptionID
  }

  static func thread(of userInfo: [AnyHashable: Any]) -> String? {
    if let thread = (userInfo["hench"] as? [String: Any])?["thread"] as? String { return thread }
    let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKQueryNotification
    return notification?.recordFields?["thread"] as? String
  }
}

/// Becomes the notification center's delegate before the app finishes launching (so a tap that launched it isn't
/// lost), keeps the registration current, and fetches when iCloud pushes a change.
public class HenchCloudAppDelegate: ExpoAppDelegateSubscriber {
  /// Before React Native starts: a new install clears what an earlier one left in the Keychain (`FreshInstall`).
  public func application(
    _ application: UIApplication, willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    FreshInstall.clearLeftovers(application)
    // As when no subscriber answers this: links that opened the app are handled in didFinishLaunching.
    return true
  }

  public func application(
    _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = CloudNotifications.shared
    Task { @MainActor in
      if await CloudNotifications.shared.status() == "granted" { CloudNotifications.shared.register() }
    }
    return true
  }

  public func application(
    _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    guard CKNotification(fromRemoteNotificationDictionary: userInfo) != nil, CloudSync.shared.isStarted else {
      completionHandler(.noData)
      return
    }
    Task {
      do {
        try await CloudSync.shared.fetchNow()
        completionHandler(.newData)
      } catch {
        completionHandler(.failed)
      }
    }
  }
}

/// A new install starts new. iOS keeps an app's Keychain items after the app is deleted, so installing Hench again
/// would find the last install's paired Mac, its token and their consent there, and skip Set Up. Nothing Hench keeps in
/// the Keychain should outlive the app, so the first launch of an install (known by a mark in its own defaults, which
/// iOS deletes with the app) clears what an earlier one left. Runs before React Native starts, so nothing has read them.
enum FreshInstall {
  static let mark = "hench.installed"

  static func clearLeftovers(_ application: UIApplication, defaults: UserDefaults = .standard) {
    guard !defaults.bool(forKey: mark) else { return }
    // Launched while the iPhone is locked (a push, straight after installing): the items can't be reached yet, and
    // can't be read either. The next launch clears them.
    guard application.isProtectedDataAvailable else { return }
    let classes = [kSecClassGenericPassword, kSecClassInternetPassword, kSecClassKey, kSecClassCertificate, kSecClassIdentity]
    let cleared = classes.allSatisfy { itemClass in
      let status = SecItemDelete([kSecClass: itemClass, kSecAttrSynchronizable: kSecAttrSynchronizableAny] as CFDictionary)
      return status == errSecSuccess || status == errSecItemNotFound
    }
    if cleared { defaults.set(true, forKey: mark) }
  }
}
