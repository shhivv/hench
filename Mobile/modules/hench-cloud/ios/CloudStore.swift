import Foundation
import SQLite3

/// The phone's copy of the `Hench` zone, in SQLite: the records it syncs (as the dictionaries JS reads), the records it
/// writes until they are sent (and the Device record's system fields after), and the sync engine's state. It is what
/// the app answers from when the Mac is asleep or the phone is offline.
final class CloudStore {
  struct Outgoing {
    let type: String
    /// Plain and encrypted values; dates as milliseconds since 1970 under `dateKeys`.
    let plain: [String: Any]
    let encrypted: [String: Any]
    let systemFields: Data?
  }

  private var db: OpaquePointer?
  private let lock = NSLock()

  init(url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK
    else {
      throw CloudStoreError.open(String(cString: sqlite3_errmsg(db)))
    }
    var excluded = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? excluded.setResourceValues(values)
    try exec("PRAGMA journal_mode=WAL")
    try exec(
      """
      CREATE TABLE IF NOT EXISTS records (name TEXT PRIMARY KEY, type TEXT NOT NULL, mac TEXT, body TEXT NOT NULL);
      CREATE INDEX IF NOT EXISTS records_mac ON records (mac);
      CREATE TABLE IF NOT EXISTS outgoing (name TEXT PRIMARY KEY, type TEXT NOT NULL, body TEXT NOT NULL, system BLOB);
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value BLOB);
      """)
  }

  deinit {
    sqlite3_close(db)
  }

  // MARK: Synced records

  /// Saves fetched records and forgets deleted ones, in one transaction.
  func apply(saved: [(name: String, type: String, mac: String?, body: [String: Any])], deleted: [String]) {
    transaction {
      for record in saved {
        guard let body = Self.json(record.body) else { continue }
        run(
          "INSERT OR REPLACE INTO records (name, type, mac, body) VALUES (?, ?, ?, ?)",
          [record.name, record.type, record.mac, body])
      }
      for name in deleted {
        run("DELETE FROM records WHERE name = ?", [name])
      }
    }
  }

  /// The stored records, of one Mac (and the Mac records of all) or of every Mac.
  func records(mac: String?, type: String? = nil) -> [[String: Any]] {
    var sql = "SELECT body FROM records"
    var arguments: [Any?] = []
    var conditions: [String] = []
    if let mac {
      conditions.append("(mac = ? OR type = 'Mac')")
      arguments.append(mac)
    }
    if let type {
      conditions.append("type = ?")
      arguments.append(type)
    }
    if !conditions.isEmpty { sql += " WHERE " + conditions.joined(separator: " AND ") }
    return query(sql, arguments) { statement in
      guard let text = sqlite3_column_text(statement, 0) else { return nil }
      let data = Data(String(cString: text).utf8)
      return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
  }

  /// Forgets everything: the iCloud account changed, or the zone was deleted (`keepOutgoing` keeps unsent records).
  func reset(keepOutgoing: Bool = false) {
    transaction {
      run("DELETE FROM records", [])
      run("DELETE FROM meta WHERE key = 'state'", [])
      if !keepOutgoing { run("DELETE FROM outgoing", []) }
    }
  }

  // MARK: Records this phone writes

  func putOutgoing(name: String, _ outgoing: Outgoing) {
    let body: [String: Any] = ["plain": outgoing.plain, "encrypted": outgoing.encrypted]
    guard let text = Self.json(body) else { return }
    lock.lock()
    defer { lock.unlock() }
    run(
      "INSERT OR REPLACE INTO outgoing (name, type, body, system) VALUES (?, ?, ?, ?)",
      [name, outgoing.type, text, outgoing.systemFields])
  }

  func outgoing(name: String) -> Outgoing? {
    query("SELECT type, body, system FROM outgoing WHERE name = ?", [name]) { statement -> Outgoing? in
      guard let type = sqlite3_column_text(statement, 0), let text = sqlite3_column_text(statement, 1) else { return nil }
      let body = (try? JSONSerialization.jsonObject(with: Data(String(cString: text).utf8))) as? [String: Any] ?? [:]
      var system: Data?
      if let bytes = sqlite3_column_blob(statement, 2) {
        system = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 2)))
      }
      return Outgoing(
        type: String(cString: type),
        plain: body["plain"] as? [String: Any] ?? [:],
        encrypted: body["encrypted"] as? [String: Any] ?? [:],
        systemFields: system)
    }.first
  }

  func removeOutgoing(name: String) {
    lock.lock()
    defer { lock.unlock() }
    run("DELETE FROM outgoing WHERE name = ?", [name])
  }

  func setSystemFields(name: String, _ data: Data?) {
    lock.lock()
    defer { lock.unlock() }
    run("UPDATE outgoing SET system = ? WHERE name = ?", [data, name])
  }

  // MARK: Sync engine state and flags

  func value(_ key: String) -> Data? {
    query("SELECT value FROM meta WHERE key = ?", [key]) { statement -> Data? in
      guard let bytes = sqlite3_column_blob(statement, 0) else { return nil }
      return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
    }.first
  }

  func setValue(_ key: String, _ data: Data?) {
    lock.lock()
    defer { lock.unlock() }
    if let data {
      run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", [key, data])
    } else {
      run("DELETE FROM meta WHERE key = ?", [key])
    }
  }

  // MARK: SQLite

  private func exec(_ sql: String) throws {
    var error: UnsafeMutablePointer<CChar>?
    if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
      let message = error.map { String(cString: $0) } ?? "unknown"
      sqlite3_free(error)
      throw CloudStoreError.query(message)
    }
  }

  private func transaction(_ body: () -> Void) {
    lock.lock()
    defer { lock.unlock() }
    try? exec("BEGIN IMMEDIATE")
    body()
    try? exec("COMMIT")
  }

  /// Runs one statement; the caller holds the lock.
  @discardableResult
  private func run(_ sql: String, _ arguments: [Any?]) -> Bool {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return false }
    defer { sqlite3_finalize(statement) }
    bind(statement, arguments)
    return sqlite3_step(statement) == SQLITE_DONE
  }

  private func query<T>(_ sql: String, _ arguments: [Any?], row: (OpaquePointer?) -> T?) -> [T] {
    lock.lock()
    defer { lock.unlock() }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(statement) }
    bind(statement, arguments)
    var out: [T] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      if let value = row(statement) { out.append(value) }
    }
    return out
  }

  private func bind(_ statement: OpaquePointer?, _ arguments: [Any?]) {
    for (offset, argument) in arguments.enumerated() {
      let index = Int32(offset + 1)
      switch argument {
      case let text as String:
        sqlite3_bind_text(statement, index, text, -1, Self.transient)
      case let data as Data:
        _ = data.withUnsafeBytes { buffer in
          sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), Self.transient)
        }
      default:
        sqlite3_bind_null(statement, index)
      }
    }
  }

  private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  private static func json(_ value: [String: Any]) -> String? {
    guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value) else {
      return nil
    }
    return String(data: data, encoding: .utf8)
  }
}

enum CloudStoreError: Error {
  case open(String)
  case query(String)
}
