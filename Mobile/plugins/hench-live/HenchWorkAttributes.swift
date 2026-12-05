import ActivityKit
import Foundation

/// Work on the Mac as a Live Activity. The same type as the app's (modules/hench-cloud/ios/LiveWork.swift), which is
/// how the system matches them: keep the two the same.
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
