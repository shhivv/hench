import CloudKit
import Foundation
import HostKit
import Security

/// Whether this process may use CloudKit. CloudKit ends a process that uses it without the iCloud entitlement, so
/// nothing in Hench creates a `CKContainer` before this says yes; a copy of Hench signed without it (no provisioning
/// profile, `swift build`, tests) simply runs without Hench Cloud.
public enum CloudEntitlement {
    /// Why Hench Cloud can't run in this process, in a sentence; nil when it can.
    public static let missing: String? = check()

    static func check() -> String? {
        guard let task = SecTaskCreateFromSelf(nil) else { return "the app's entitlements could not be read" }
        func strings(_ key: String) -> [String] {
            (SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? [String]) ?? []
        }
        guard strings("com.apple.developer.icloud-services").contains("CloudKit") else {
            return "this copy of Hench is not signed with the iCloud (CloudKit) entitlement"
        }
        guard strings("com.apple.developer.icloud-container-identifiers").contains(CloudSchema.containerID) else {
            return "this copy of Hench is not signed for the iCloud container \(CloudSchema.containerID)"
        }
        return nil
    }
}

/// Hench Cloud's records in iCloud, through CKSyncEngine: Hench's zone of the private database of container
/// `iCloud.com.getaero.app`. The engine sends and fetches on its own schedule and on pushes; `send` and `fetch` ask it
/// to now. Content fields go in `encryptedValues`; routing fields are plain (`CloudSchema`).
public actor CloudKitStore: CloudStore, CKSyncEngineDelegate {
    private let directory: URL
    private let zoneID = CKRecordZone.ID(zoneName: CloudSchema.zoneName)
    private let log = HostLog.logger("cloud")
    private var engine: CKSyncEngine?
    /// What to tell Hench Cloud, delivered in order by one task. The engine's callbacks never wait for Hench Cloud: it
    /// answers a fetched command by sending, and the engine may not send until its callback has returned.
    private var outbox: AsyncStream<CloudStoreEvent>.Continuation?
    private var delivery: Task<Void, Never>?
    /// What to save, by name, until iCloud has it.
    private var content: [String: CloudRecord] = [:]
    /// Each record's version, and the version last handed to the engine: a record changed since it was sent is sent again.
    private var versions: [String: Int] = [:]
    private var sentVersions: [String: Int] = [:]
    /// Each record's system fields (its change tag) as iCloud last returned them, so that a save replaces it.
    private var systemFields: [String: Data] = [:]
    /// Whether the engine's state was kept from an earlier run: signing in then means another account's records.
    private var hadState = false
    private var signedOut = false
    private var sending = false
    private var sendAgain = false
    private var loggedErrors: Set<String> = []

    /// `directory` keeps the engine's state between runs.
    public init(directory: URL) {
        self.directory = directory
    }

    private var stateURL: URL { directory.appendingPathComponent("engine-state.json") }
    private var zoneMarker: URL { directory.appendingPathComponent("zone-saved") }

    public func start(_ events: @escaping @Sendable (CloudStoreEvent) async -> Void) async {
        guard engine == nil else { return }
        // Never reached without the entitlement (CloudSync is not made then), but CloudKit would end the process.
        guard CloudEntitlement.missing == nil else { return }
        let (stream, continuation) = AsyncStream.makeStream(of: CloudStoreEvent.self)
        outbox = continuation
        delivery = Task { for await event in stream { await events(event) } }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let saved = (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        hadState = saved != nil
        let container = CKContainer(identifier: CloudSchema.containerID)
        let engine = CKSyncEngine(CKSyncEngine.Configuration(database: container.privateCloudDatabase, stateSerialization: saved, delegate: self))
        self.engine = engine
        if !FileManager.default.fileExists(atPath: zoneMarker.path) {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        }
        let log = log
        Task {
            do {
                let status = try await container.accountStatus()
                log.info("iCloud account: \(Self.describe(status), privacy: .public)")
            } catch {
                log.error("iCloud account status unknown: \(String(describing: error), privacy: .public)")
            }
        }
    }

    public func stop() async {
        await engine?.cancelOperations()
        engine = nil
        outbox?.finish()
        outbox = nil
        delivery = nil
    }

    public func eraseAll() async throws {
        await stop()
        guard CloudEntitlement.missing == nil else { return }
        let database = CKContainer(identifier: CloudSchema.containerID).privateCloudDatabase
        do {
            _ = try await database.deleteRecordZone(withID: zoneID)
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            // Already gone: nothing of Hench's is left in this iCloud.
        }
        content = [:]
        versions = [:]
        sentVersions = [:]
        systemFields = [:]
        loggedErrors = []
        hadState = false
        try? FileManager.default.removeItem(at: stateURL)
        try? FileManager.default.removeItem(at: zoneMarker)
    }

    private func tell(_ event: CloudStoreEvent) {
        outbox?.yield(event)
    }

    public func save(_ records: [CloudRecord]) async {
        for record in records {
            content[record.name] = record
            versions[record.name, default: 0] += 1
        }
        engine?.state.add(pendingRecordZoneChanges: records.map { .saveRecord(recordID($0.name)) })
    }

    public func delete(_ names: [String]) async {
        for name in names {
            content[name] = nil
            versions[name] = nil
            sentVersions[name] = nil
        }
        engine?.state.remove(pendingRecordZoneChanges: names.map { .saveRecord(recordID($0)) })
        engine?.state.add(pendingRecordZoneChanges: names.map { .deleteRecord(recordID($0)) })
    }

    /// Sends now. A send asked for while one is under way follows it, so nothing waits for the engine's own schedule.
    public func send() async {
        guard let engine else { return }
        if sending {
            sendAgain = true
            return
        }
        sending = true
        defer { sending = false }
        repeat {
            sendAgain = false
            do {
                try await engine.sendChanges()
            } catch {
                logOnce("send", "sending to iCloud failed: \(error)")
            }
        } while sendAgain && self.engine != nil
    }

    public func fetch() async {
        do {
            try await engine?.fetchChanges()
        } catch {
            logOnce("fetch", "fetching from iCloud failed: \(error)")
        }
    }

    // MARK: CKSyncEngineDelegate

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            try? writePrivately(update.stateSerialization, to: stateURL)
        case .accountChange(let change):
            await accountChanged(change.changeType, syncEngine)
        case .fetchedDatabaseChanges(let changes):
            // The zone was deleted (iCloud data reset, or another device): make it again and write everything again.
            if changes.deletions.contains(where: { $0.zoneID == zoneID }) {
                forget(syncEngine)
                tell(.reset)
            }
        case .fetchedRecordZoneChanges(let changes):
            await fetched(changes)
        case .sentDatabaseChanges(let sent):
            if sent.savedZones.contains(where: { $0.zoneID == zoneID }) {
                FileManager.default.createFile(atPath: zoneMarker.path, contents: nil)
            }
            for failure in sent.failedZoneSaves { logOnce("zone-\(failure.error.code.rawValue)", "saving Hench's zone failed: \(failure.error)") }
        case .sentRecordZoneChanges(let sent):
            await sentChanges(sent, syncEngine)
        default:
            break
        }
    }

    public func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async
        -> CKSyncEngine.RecordZoneChangeBatch? {
        var saves: [CKRecord] = []
        var deletes: [CKRecord.ID] = []
        var size = 0
        var gone: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in syncEngine.state.pendingRecordZoneChanges where context.options.scope.contains(change) {
            switch change {
            case .saveRecord(let id):
                guard let record = content[id.recordName] else {
                    // Its content went (deleted since, or dropped after a failure): nothing to send.
                    gone.append(change)
                    continue
                }
                saves.append(ckRecord(record))
                sentVersions[record.name] = versions[record.name]
                size += record.encrypted.values.reduce(200) { $0 + $1.utf8.count }
            case .deleteRecord(let id):
                deletes.append(id)
                size += 100
            @unknown default:
                continue
            }
            // A request holds at most 400 records and about 2 MB; stay well under both.
            if saves.count + deletes.count >= 200 || size >= 800_000 { break }
        }
        if !gone.isEmpty { syncEngine.state.remove(pendingRecordZoneChanges: gone) }
        guard !saves.isEmpty || !deletes.isEmpty else { return nil }
        return CKSyncEngine.RecordZoneChangeBatch(recordsToSave: saves, recordIDsToDelete: deletes)
    }

    // MARK: Events

    private func accountChanged(_ change: CKSyncEngine.Event.AccountChange.ChangeType, _ syncEngine: CKSyncEngine) async {
        switch change {
        case .signIn:
            log.info("iCloud: signed in")
            // A first sign-in finds nothing written yet. Signing in after a sign-out (or to an account other than the
            // one the saved state belonged to) means writing everything again for this account.
            guard hadState || signedOut else { return }
            signedOut = false
            forget(syncEngine)
            tell(.reset)
        case .signOut:
            log.info("iCloud: signed out")
            signedOut = true
            forget(syncEngine)
        case .switchAccounts:
            log.info("iCloud: switched accounts")
            forget(syncEngine)
            tell(.reset)
        @unknown default:
            break
        }
    }

    /// Forgets what this Mac knew of iCloud's records, and makes the zone again at the next send.
    private func forget(_ syncEngine: CKSyncEngine) {
        content = [:]
        versions = [:]
        sentVersions = [:]
        systemFields = [:]
        try? FileManager.default.removeItem(at: zoneMarker)
        syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
    }

    private func fetched(_ changes: CKSyncEngine.Event.FetchedRecordZoneChanges) async {
        var saved: [CloudRecord] = []
        for modification in changes.modifications where modification.record.recordID.zoneID == zoneID {
            let record = modification.record
            // This Mac's own records come back too: keep their change tags current.
            if systemFields[record.recordID.recordName] != nil { systemFields[record.recordID.recordName] = Self.systemFields(of: record) }
            saved.append(Self.cloudRecord(record))
        }
        var deleted: [(name: String, type: String)] = []
        for deletion in changes.deletions where deletion.recordID.zoneID == zoneID {
            systemFields[deletion.recordID.recordName] = nil
            deleted.append((deletion.recordID.recordName, deletion.recordType))
        }
        guard !saved.isEmpty || !deleted.isEmpty else { return }
        tell(.fetched(saved: saved, deleted: deleted))
    }

    private func sentChanges(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, _ syncEngine: CKSyncEngine) async {
        var again: [CKSyncEngine.PendingRecordZoneChange] = []
        var zoneMissing = false
        var saved: [CloudRecord] = []
        for record in sent.savedRecords {
            let name = record.recordID.recordName
            systemFields[name] = Self.systemFields(of: record)
            saved.append(Self.cloudRecord(record))
            if (versions[name] ?? 0) > (sentVersions[name] ?? 0) {
                // It changed while it was on its way: send the newer one.
                again.append(.saveRecord(record.recordID))
            } else {
                content[name] = nil
                versions[name] = nil
                sentVersions[name] = nil
            }
        }
        for failure in sent.failedRecordSaves {
            let id = failure.record.recordID
            switch failure.error.code {
            case .serverRecordChanged:
                // iCloud has a newer copy (or this Mac lost its change tag): save over it, with its tag.
                if let server = failure.error.serverRecord { systemFields[id.recordName] = Self.systemFields(of: server) }
                again.append(.saveRecord(id))
            case .zoneNotFound:
                zoneMissing = true
                systemFields[id.recordName] = nil
                again.append(.saveRecord(id))
            case .unknownItem:
                systemFields[id.recordName] = nil
                again.append(.saveRecord(id))
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated, .operationCancelled,
                 .requestRateLimited, .quotaExceeded:
                // The engine tries these again on its own.
                break
            default:
                logOnce("save-\(failure.error.code.rawValue)", "iCloud refused a \(failure.record.recordType) record: \(failure.error)")
                content[id.recordName] = nil
                versions[id.recordName] = nil
                sentVersions[id.recordName] = nil
            }
        }
        var deleted = sent.deletedRecordIDs.map(\.recordName)
        for (id, error) in sent.failedRecordDeletes {
            if error.code == .unknownItem {
                deleted.append(id.recordName)
            } else if ![.networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated, .operationCancelled,
                        .requestRateLimited].contains(error.code) {
                logOnce("delete-\(error.code.rawValue)", "iCloud refused a deletion: \(error)")
            }
        }
        for name in deleted { systemFields[name] = nil }
        if zoneMissing {
            forget(syncEngine)
            tell(.reset)
        }
        if !again.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: again)
            if sending { sendAgain = true } else { Task { await self.send() } }
        }
        if !saved.isEmpty || !deleted.isEmpty { tell(.sent(saved: saved, deleted: deleted)) }
    }

    // MARK: Records

    private func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    private func ckRecord(_ record: CloudRecord) -> CKRecord {
        let ck = systemFields[record.name].flatMap(Self.record(fromSystemFields:))
            ?? CKRecord(recordType: record.type, recordID: recordID(record.name))
        for (key, value) in record.plain {
            switch value {
            case .string(let text): ck[key] = text as NSString
            case .int(let number): ck[key] = NSNumber(value: number)
            case .date(let date): ck[key] = date as NSDate
            }
        }
        for (key, value) in record.encrypted { ck.encryptedValues[key] = value as NSString }
        for (key, file) in record.assets { ck[key] = CKAsset(fileURL: file) }
        return ck
    }

    /// A record as Hench Cloud sees it: the fields the schema gives its type. An encrypted field saved as bytes is read
    /// as UTF-8 text.
    static func cloudRecord(_ record: CKRecord) -> CloudRecord {
        let type = record.recordType
        var plain: [String: CloudField] = [:]
        for key in CloudSchema.plain[type] ?? [] {
            switch record[key] {
            case let text as String: plain[key] = .string(text)
            case let date as Date: plain[key] = .date(date)
            case let number as NSNumber: plain[key] = .int(number.int64Value)
            default: break
            }
        }
        var encrypted: [String: String] = [:]
        for key in CloudSchema.encrypted[type] ?? [] {
            if let text = record.encryptedValues[key] as? String {
                encrypted[key] = text
            } else if let data = record.encryptedValues[key] as? Data {
                encrypted[key] = String(decoding: data, as: UTF8.self)
            }
        }
        var assets: [String: URL] = [:]
        for key in CloudSchema.assets[type] ?? [] {
            if let asset = record[key] as? CKAsset, let file = asset.fileURL { assets[key] = file }
        }
        return CloudRecord(type: type, name: record.recordID.recordName, plain: plain, encrypted: encrypted, assets: assets)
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

    private func logOnce(_ key: String, _ message: String) {
        guard loggedErrors.insert(key).inserted else { return }
        log.error("\(message, privacy: .public)")
    }

    private static func describe(_ status: CKAccountStatus) -> String {
        switch status {
        case .available: return "available"
        case .noAccount: return "no account (Hench Cloud waits for one)"
        case .restricted: return "restricted"
        case .temporarilyUnavailable: return "temporarily unavailable"
        case .couldNotDetermine: return "could not determine"
        @unknown default: return "unknown"
        }
    }
}
