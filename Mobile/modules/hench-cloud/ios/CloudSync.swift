import CloudKit
import Foundation

/// Hench Cloud on the phone (docs/hench-cloud.md): a `CKSyncEngine` on the person's private database, in Hench's zone.
/// It keeps a copy of the records the Mac writes (`Mac`, `Thread`, `Event`, `Reply`, `Frame`, `Action`) in `CloudStore`
/// and tells JS what changed, and sends what the phone writes (`Command`, `Device`, deleted `Reply`s).
final class CloudSync: CKSyncEngineDelegate, @unchecked Sendable {
  static let containerID = "iCloud.com.getaero.app"
  static let zoneID = CKRecordZone.ID(zoneName: "Aero", ownerName: CKCurrentUserDefaultName)
  /// The record types the phone keeps; the rest (its own `Command`s and `Device`, `Alert`s) it only writes or ignores.
  static let syncedTypes: Set<String> = ["Mac", "Thread", "Event", "Reply", "Frame", "Action"]
  /// Fields saved as dates.
  static let dateKeys: Set<String> = ["at", "seenAt", "updatedAt"]

  /// One per app: the module and the app delegate (pushes) share it.
  static let shared = CloudSync()

  lazy var container = CKContainer(identifier: Self.containerID)
  /// Receives `onChanges`, `onReset` and `onCommandFailed`.
  var emit: ((String, [String: Any]) -> Void)?

  private let lock = NSLock()
  private var engine: CKSyncEngine?
  private var storeInstance: CloudStore?
  private var fetching: Task<Void, Error>?
  /// What the person entered to sign in (`sign_in.respond` commands) on its way to the Mac: in memory only, never in
  /// `outgoing` (which is on disk), and forgotten once sent, taken back, failed, or `signInLifetime` old.
  private var signIns: [String: SignInCommand] = [:]
  /// How many times each command was sent again after iCloud turned it away for a moment.
  private var resends: [String: Int] = [:]
  /// The Mac refuses a sign-in this old.
  static let signInLifetime: TimeInterval = 120

  private struct SignInCommand {
    let mac: String
    let device: String
    let json: String
    let at: Date
  }

  var isStarted: Bool {
    lock.lock()
    defer { lock.unlock() }
    return engine != nil
  }

  func store() throws -> CloudStore {
    lock.lock()
    defer { lock.unlock() }
    if let storeInstance { return storeInstance }
    let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    // Earlier versions kept it under the app's name before Hench: moved once, so syncing picks up where it was.
    let folder = base.appendingPathComponent("HenchCloud", isDirectory: true)
    let earlier = base.appendingPathComponent("AeroCloud", isDirectory: true)
    if FileManager.default.fileExists(atPath: earlier.path), !FileManager.default.fileExists(atPath: folder.path) {
      try? FileManager.default.moveItem(at: earlier, to: folder)
    }
    let store = try CloudStore(url: folder.appendingPathComponent("cloud.sqlite"))
    storeInstance = store
    return store
  }

  /// Starts syncing (once). The engine fetches at once, and on every push.
  func start() throws {
    let store = try store()
    lock.lock()
    defer { lock.unlock() }
    guard engine == nil else { return }
    var state: CKSyncEngine.State.Serialization?
    if let data = store.value("state") {
      state = try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }
    let configuration = CKSyncEngine.Configuration(
      database: container.privateCloudDatabase, stateSerialization: state, delegate: self)
    engine = CKSyncEngine(configuration)
  }

  func stop() {
    lock.lock()
    engine = nil
    fetching?.cancel()
    fetching = nil
    signIns.removeAll()
    lock.unlock()
  }

  private func currentEngine() -> CKSyncEngine? {
    lock.lock()
    defer { lock.unlock() }
    return engine
  }

  /// Fetches now; a fetch already on its way is joined rather than repeated.
  func fetchNow() async throws {
    guard let engine = currentEngine() else { return }
    let task = lock.withLock {
      if let fetching { return fetching }
      let task = Task { try await engine.fetchChanges() }
      fetching = task
      return task
    }
    defer {
      lock.withLock {
        if fetching == task { fetching = nil }
      }
    }
    try await task.value
  }

  /// A push arrived: fetch soon, without waiting.
  func fetchSoon() {
    Task { try? await self.fetchNow() }
  }

  // MARK: What the phone writes

  /// Saves a `Command` (`command.<mac>.<uuid>`) and sends it at once.
  func saveCommand(mac: String, device: String, uuid: String, json: String) async throws {
    let name = "command.\(mac).\(uuid)"
    try store().putOutgoing(
      name: name,
      .init(
        type: "Command",
        plain: ["mac": mac, "device": device, "at": Date().timeIntervalSince1970 * 1000],
        encrypted: ["json": json], systemFields: nil))
    try await send(.saveRecord(recordID(name)))
  }

  /// Sends a `Command` that carries what the person entered to sign in, like `saveCommand` but kept in memory only, so
  /// it is never written to this phone's disk. It goes in the record's encrypted `json`, and the Mac deletes the record
  /// as soon as it reads it. Throws when it can't be sent now, and is then forgotten.
  func sendSignIn(mac: String, device: String, uuid: String, json: String) async throws {
    let name = "command.\(mac).\(uuid)"
    lock.withLock { signIns[name] = SignInCommand(mac: mac, device: device, json: json, at: Date()) }
    do {
      try await send(.saveRecord(recordID(name)))
    } catch {
      forgetSignIn(name)
      throw error
    }
  }

  private func forgetSignIn(_ name: String) {
    lock.withLock { _ = signIns.removeValue(forKey: name) }
  }

  /// The sign-in command `name`, unless it's too old to be of use (it's then forgotten).
  private func signIn(_ name: String) -> SignInCommand? {
    lock.withLock {
      guard let command = signIns[name] else { return nil }
      guard Date().timeIntervalSince(command.at) < Self.signInLifetime else {
        signIns.removeValue(forKey: name)
        return nil
      }
      return command
    }
  }

  /// Takes back a `Command`: unsent, it is dropped; sent, it is deleted (if the Mac hasn't handled it yet).
  func cancelCommand(name: String) async throws {
    forgetSignIn(name)
    guard let engine = currentEngine() else { return }
    let id = recordID(name)
    let unsent = engine.state.pendingRecordZoneChanges.contains(.saveRecord(id))
    try store().removeOutgoing(name: name)
    if unsent {
      engine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
    } else {
      try await send(.deleteRecord(id))
    }
  }

  /// Deletes a `Reply` this phone has read. It leaves the copy at once; iCloud follows with the next send.
  func deleteReply(name: String) throws {
    try store().apply(saved: [], deleted: [name])
    currentEngine()?.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID(name))])
  }

  /// Drops a record from the copy only, leaving it in iCloud: an `Action` this phone has taken, which the Mac deletes.
  func forget(name: String) throws {
    try store().apply(saved: [], deleted: [name])
  }

  /// Saves this phone's `Device` record (`device.<id>`), so the Mac can list the iPhones that reach it.
  func saveDevice(id: String, info: String) async throws {
    let name = "device.\(id)"
    let store = try store()
    store.putOutgoing(
      name: name,
      .init(
        type: "Device", plain: ["seenAt": Date().timeIntervalSince1970 * 1000], encrypted: ["info": info],
        systemFields: store.outgoing(name: name)?.systemFields))
    try await send(.saveRecord(recordID(name)))
  }

  private func send(_ change: CKSyncEngine.PendingRecordZoneChange) async throws {
    guard let engine = currentEngine() else { throw CloudNotStartedException() }
    if (try? store().value("zone")) == nil {
      engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
    }
    engine.state.add(pendingRecordZoneChanges: [change])
    try await engine.sendChanges()
  }

  private func recordID(_ name: String) -> CKRecord.ID {
    CKRecord.ID(recordName: name, zoneID: Self.zoneID)
  }

  /// The record to send for `id`: a sign-in from memory, anything else from what was saved in `outgoing`.
  private func record(for id: CKRecord.ID) -> CKRecord? {
    if let command = signIn(id.recordName) {
      let record = CKRecord(recordType: "Command", recordID: id)
      record["mac"] = command.mac as NSString
      record["device"] = command.device as NSString
      record["at"] = command.at as NSDate
      record.encryptedValues["json"] = command.json as NSString
      return record
    }
    guard let outgoing = try? store().outgoing(name: id.recordName) else { return nil }
    let record = outgoing.systemFields.flatMap(Self.record(fromSystemFields:))
      ?? CKRecord(recordType: outgoing.type, recordID: id)
    for (key, value) in outgoing.plain { record[key] = Self.recordValue(key, value) }
    for (key, value) in outgoing.encrypted { record.encryptedValues[key] = Self.recordValue(key, value) }
    return record
  }

  // MARK: CKSyncEngineDelegate

  func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
    guard let store = try? store() else { return }
    switch event {
    case .stateUpdate(let update):
      if let data = try? JSONEncoder().encode(update.stateSerialization) { store.setValue("state", data) }

    case .accountChange(let change):
      switch change.changeType {
      case .signIn:
        break
      case .signOut, .switchAccounts:
        // Another person's (or nobody's) iCloud: nothing of the last one's stays on the phone.
        lock.withLock { signIns.removeAll() }
        store.reset()
        emit?("onReset", ["reason": "account"])
      @unknown default:
        break
      }

    case .fetchedDatabaseChanges(let changes):
      if changes.deletions.contains(where: { $0.zoneID == Self.zoneID }) {
        store.reset(keepOutgoing: true)
        store.setValue("zone", nil)
        emit?("onReset", ["reason": "zone"])
      }

    case .fetchedRecordZoneChanges(let changes):
      var saved: [(name: String, type: String, mac: String?, body: [String: Any])] = []
      var changed: [[String: Any]] = []
      for modification in changes.modifications {
        let record = modification.record
        guard Self.syncedTypes.contains(record.recordType) else { continue }
        let body = Self.dictionary(from: record)
        saved.append((record.recordID.recordName, record.recordType, Self.mac(of: record), body))
        changed.append(body)
      }
      var deleted: [[String: Any]] = []
      for deletion in changes.deletions where Self.syncedTypes.contains(deletion.recordType) {
        deleted.append(["name": deletion.recordID.recordName, "type": deletion.recordType])
      }
      guard !saved.isEmpty || !deleted.isEmpty else { return }
      store.apply(saved: saved, deleted: deleted.compactMap { $0["name"] as? String })
      emit?("onChanges", ["changed": changed, "deleted": deleted])
      Self.showWork(saved)

    case .sentDatabaseChanges(let sent):
      if sent.savedZones.contains(where: { $0.zoneID == Self.zoneID }) { store.setValue("zone", Data([1])) }

    case .sentRecordZoneChanges(let sent):
      handleSent(sent, store: store, engine: syncEngine)

    default:
      break
    }
  }

  func nextRecordZoneChangeBatch(
    _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
  ) async -> CKSyncEngine.RecordZoneChangeBatch? {
    let changes = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
    return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { id in
      if let record = self.record(for: id) { return record }
      // Nothing to send any more (a command taken back).
      syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
      return nil
    }
  }

  private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, store: CloudStore, engine: CKSyncEngine) {
    for record in sent.savedRecords {
      let name = record.recordID.recordName
      if record.recordType == "Command" {
        // The Mac deletes it once handled; the phone keeps nothing of it.
        lock.withLock { _ = resends.removeValue(forKey: name) }
        forgetSignIn(name)
        store.removeOutgoing(name: name)
      } else {
        store.setSystemFields(name: name, Self.systemFields(of: record))
      }
    }
    var retry: [CKSyncEngine.PendingRecordZoneChange] = []
    var saveZone = false
    for failure in sent.failedRecordSaves {
      let id = failure.record.recordID
      switch failure.error.code {
      case .serverRecordChanged:
        // Only the Device record is saved twice: take the server's copy and put this phone's values on it again.
        if let server = failure.error.serverRecord {
          store.setSystemFields(name: id.recordName, Self.systemFields(of: server))
        }
        retry.append(.saveRecord(id))
      case .zoneNotFound:
        saveZone = true
        retry.append(.saveRecord(id))
      case .unknownItem:
        store.setSystemFields(name: id.recordName, nil)
        retry.append(.saveRecord(id))
      case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated,
        .operationCancelled, .requestRateLimited:
        // The engine tries these again itself.
        break
      case .batchRequestFailed where resend(id.recordName),
        .accountTemporarilyUnavailable where resend(id.recordName),
        .serverResponseLost where resend(id.recordName),
        .internalError where resend(id.recordName):
        // Turned away for a moment (another record in its batch failed, or iCloud wasn't ready right after the
        // iPhone was unlocked): sent again, a few times at most. (A `where` binds to one pattern only, so each has
        // its own: one after the list would cap only the last.)
        retry.append(.saveRecord(id))
      default:
        forgetSignIn(id.recordName)
        store.removeOutgoing(name: id.recordName)
        lock.withLock { _ = resends.removeValue(forKey: id.recordName) }
        if failure.record.recordType == "Command" {
          NSLog("Hench Cloud: iCloud refused a command: %@", "\(failure.error.code.rawValue) \(failure.error.localizedDescription)")
          emit?("onCommandFailed", ["name": id.recordName, "message": Self.reason(failure.error)])
        }
      }
    }
    if saveZone {
      store.setValue("zone", nil)
      engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
    }
    if !retry.isEmpty { engine.state.add(pendingRecordZoneChanges: retry) }
  }

  /// Whether to send a command again after iCloud turned it away for a moment: up to three times.
  private func resend(_ name: String) -> Bool {
    lock.withLock {
      resends[name, default: 0] += 1
      return resends[name]! <= 3
    }
  }

  /// Why iCloud refused a command, in words for the person.
  static func reason(_ error: CKError) -> String {
    switch error.code {
    case .quotaExceeded: return "your iCloud storage is full"
    case .notAuthenticated: return "this iPhone isn't signed in to iCloud"
    case .permissionFailure, .managedAccountRestricted: return "iCloud doesn't let Hench save here"
    case .limitExceeded: return "it's too big to send through iCloud"
    case .accountTemporarilyUnavailable: return "your iCloud account isn't available right now"
    default: return "iCloud error \(error.code.rawValue)"
    }
  }

  // MARK: Records as JS sees them

  /// `{type, name, fields}`: plain and decrypted values together, dates as milliseconds since 1970, JSON kept as text,
  /// and an asset (the `Frame`'s `image`) as base64.
  /// Main-thread events just fetched, for a Live Activity that's showing (`LiveWork`): in the background too.
  static func showWork(_ saved: [(name: String, type: String, mac: String?, body: [String: Any])]) {
    var byMac: [String: [(seq: Double, event: [String: Any])]] = [:]
    for record in saved where record.type == "Event" {
      guard let fields = record.body["fields"] as? [String: Any], fields["thread"] as? String == "main",
        let mac = record.mac ?? fields["mac"] as? String, let json = fields["json"] as? String,
        let data = json.data(using: .utf8), let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { continue }
      byMac[mac, default: []].append((seq: (event["seq"] as? Double) ?? 0, event: event))
    }
    for (mac, events) in byMac {
      LiveWork.shared.apply(events.sorted { $0.seq < $1.seq }.map(\.event), mac: mac, live: false)
    }
  }

  static func dictionary(from record: CKRecord) -> [String: Any] {
    var fields: [String: Any] = [:]
    for key in record.allKeys() {
      if let value = jsValue(record[key]) { fields[key] = value }
    }
    for key in record.encryptedValues.allKeys() {
      if let value = jsValue(record.encryptedValues[key]) { fields[key] = value }
    }
    return ["type": record.recordType, "name": record.recordID.recordName, "fields": fields]
  }

  private static func jsValue(_ value: Any?) -> Any? {
    switch value {
    case let text as String:
      return text
    case let date as Date:
      return date.timeIntervalSince1970 * 1000
    case let number as NSNumber:
      return number
    case let data as Data:
      return String(data: data, encoding: .utf8) ?? data.base64EncodedString()
    case let asset as CKAsset:
      return asset.fileURL.flatMap { try? Data(contentsOf: $0) }?.base64EncodedString()
    default:
      return nil
    }
  }

  /// A value to save: dates from milliseconds; text (JSON included) always as a string, as the schema has it.
  private static func recordValue(_ key: String, _ value: Any) -> __CKRecordObjCValue? {
    if dateKeys.contains(key), let ms = value as? NSNumber {
      return Date(timeIntervalSince1970: ms.doubleValue / 1000) as NSDate
    }
    if let text = value as? String { return text as NSString }
    if let number = value as? NSNumber { return number }
    return nil
  }

  /// The Mac a record belongs to: its `mac` field, or its name (`mac.<mac>`, `frame.<mac>.<task id>`).
  private static func mac(of record: CKRecord) -> String? {
    if let mac = record["mac"] as? String { return mac }
    let parts = record.recordID.recordName.split(separator: ".", maxSplits: 2).map(String.init)
    return parts.count >= 2 ? parts[1] : nil
  }

  static func systemFields(of record: CKRecord) -> Data {
    let coder = NSKeyedArchiver(requiringSecureCoding: true)
    record.encodeSystemFields(with: coder)
    coder.finishEncoding()
    return coder.encodedData
  }

  static func record(fromSystemFields data: Data) -> CKRecord? {
    guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
    coder.requiresSecureCoding = true
    defer { coder.finishDecoding() }
    return CKRecord(coder: coder)
  }
}
