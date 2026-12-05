import ActivityKit
import AppIntents
import CloudKit
import Foundation

/// Allow or Don't Allow on the Live Activity: `approval.respond`, saved as a command through iCloud, as the app sends
/// it (docs/hench-cloud.md). iOS asks them to unlock the iPhone first. It runs in the app (a Live Activity's intents
/// do), which is set up with the Mac in the app group; purchases and deletions are never answered here (Face ID, in
/// the app).
struct AnswerHenchIntent: LiveActivityIntent {
  static let title: LocalizedStringResource = "Answer Hench"
  static let description = IntentDescription("Allows, or doesn’t, what Hench asked to do on your computer.")
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  static let isDiscoverable = false

  @Parameter(title: "Approval") var approval: String
  @Parameter(title: "Task") var task: String
  @Parameter(title: "Computer") var mac: String
  @Parameter(title: "Allow") var allow: Bool

  init() {}

  init(approval: String, task: String, mac: String, allow: Bool) {
    self.approval = approval
    self.task = task
    self.mac = mac
    self.allow = allow
  }

  func perform() async throws -> some IntentResult {
    guard let defaults = UserDefaults(suiteName: "group.com.getaero.app.mobile"), defaults.string(forKey: "share.mac") == mac,
      let device = defaults.string(forKey: "share.device")
    else { return .result() }
    let uuid = UUID().uuidString.lowercased()
    let zone = CKRecordZone.ID(zoneName: "Aero", ownerName: CKCurrentUserDefaultName)
    let record = CKRecord(recordType: "Command", recordID: CKRecord.ID(recordName: "command.\(mac).\(uuid)", zoneID: zone))
    record["mac"] = mac
    record["device"] = device
    record["at"] = Date()
    let json: [String: Any] = ["type": "approval.respond", "id": uuid, "approval_id": approval, "decision": allow ? "approve" : "deny"]
    record.encryptedValues["json"] = String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
    _ = try await CKContainer(identifier: "iCloud.com.getaero.app").privateCloudDatabase.save(record)
    // Shown at once; Hench's next events say how it went.
    for activity in Activity<HenchWorkAttributes>.activities where activity.attributes.task == task {
      var state = activity.content.state
      guard state.approval?.id == approval else { continue }
      state.approval = nil
      state.status = "running"
      state.line = allow ? "Allowed" : "You didn’t allow it"
      await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(15 * 60)))
    }
    return .result()
  }
}
