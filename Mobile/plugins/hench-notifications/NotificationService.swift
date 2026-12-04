import CloudKit
import UserNotifications

/// Puts the real words into a notification from Hench. The push itself says only "New message" (iCloud's subscription
/// can't read encrypted fields); this fetches the `Alert` it is about from the person's private database, decrypts its
/// `title` and `body` on the phone, and shows those. If it can't in time, "New message" stays.
final class NotificationService: UNNotificationServiceExtension {
  private static let containerID = "iCloud.com.getaero.app"

  private let lock = NSLock()
  private var contentHandler: ((UNNotificationContent) -> Void)?
  private var content: UNMutableNotificationContent?

  override func didReceive(
    _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
    lock.lock()
    self.contentHandler = contentHandler
    self.content = content
    lock.unlock()

    guard let notification = CKNotification(fromRemoteNotificationDictionary: request.content.userInfo) as? CKQueryNotification,
      let recordID = notification.recordID
    else {
      finish()
      return
    }
    if let thread = notification.recordFields?["thread"] as? String {
      update { $0.threadIdentifier = thread; $0.userInfo["hench"] = ["thread": thread] }
    }
    CKContainer(identifier: Self.containerID).privateCloudDatabase.fetch(withRecordID: recordID) { [weak self] record, _ in
      if let record { self?.show(record) }
      self?.finish()
    }
  }

  override func serviceExtensionTimeWillExpire() {
    finish()
  }

  private func show(_ record: CKRecord) {
    let title = (record.encryptedValues["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let body = (record.encryptedValues["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    var info: [String: Any] = [:]
    for key in ["thread", "event", "mac"] {
      if let value = record[key] as? String { info[key] = value }
    }
    update { content in
      if let title, !title.isEmpty { content.title = title }
      if let body, !body.isEmpty { content.body = body }
      if let thread = info["thread"] as? String { content.threadIdentifier = thread }
      content.userInfo["hench"] = info
    }
  }

  private func update(_ change: (UNMutableNotificationContent) -> Void) {
    lock.lock()
    defer { lock.unlock() }
    if let content { change(content) }
  }

  /// Delivers the notification, once.
  private func finish() {
    lock.lock()
    let handler = contentHandler
    let content = content
    contentHandler = nil
    lock.unlock()
    if let handler, let content { handler(content) }
  }
}
