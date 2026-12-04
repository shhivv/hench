import Foundation
import SQLite3

/// Reads another app's SQLite database (Messages, Mail, Notes, a browser's history), never writing it. A database its
/// app keeps locked (Chromium browsers' history while they run) is read from a copy.
final class SQLiteReader {
    enum Failure: Error, Equatable {
        /// The file isn't there: the app isn't used here.
        case missing
        /// macOS won't let Hench read it (Full Disk Access), or it isn't a database.
        case notAllowed
        case query(String)
        /// A locked database couldn't be copied.
        case copy(String)
    }

    enum Value: Equatable {
        case int(Int64), double(Double), text(String), blob(Data), null
    }

    struct Row {
        let values: [String: Value]
        subscript(_ column: String) -> Value { values[column] ?? .null }
        func string(_ column: String) -> String? {
            switch self[column] {
            case .text(let text): text.isEmpty ? nil : text
            case .int(let int): String(int)
            case .double(let double): String(double)
            default: nil
            }
        }
        func int(_ column: String) -> Int64? {
            switch self[column] {
            case .int(let int): int
            case .double(let double): Int64(double)
            case .text(let text): Int64(text)
            default: nil
            }
        }
        func double(_ column: String) -> Double? {
            switch self[column] {
            case .int(let int): Double(int)
            case .double(let double): double
            case .text(let text): Double(text)
            default: nil
            }
        }
        func data(_ column: String) -> Data? {
            if case .blob(let data) = self[column] { return data }
            return nil
        }
    }

    private var db: OpaquePointer?
    private var copy: URL?

    /// Opens `path` read-only; `copying`: reads a copy of it (and its journal), for a database its app keeps locked.
    init(path: String, copying: Bool = false) throws {
        var opened = path
        if access(path, F_OK) != 0, errno == ENOENT { throw Failure.missing }
        if copying {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hench-context-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = folder.appendingPathComponent((path as NSString).lastPathComponent)
                try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: target)
                for suffix in ["-wal", "-journal"] where FileManager.default.fileExists(atPath: path + suffix) {
                    try? FileManager.default.copyItem(at: URL(fileURLWithPath: path + suffix), to: URL(fileURLWithPath: target.path + suffix))
                }
                copy = folder
                opened = target.path
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw Failure.copy((error as NSError).localizedDescription)
            }
        }
        guard sqlite3_open_v2(opened, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            close()
            throw Failure.notAllowed
        }
        sqlite3_busy_timeout(db, 2000)
        // Opening is lazy: reading the schema says whether macOS lets it be read.
        guard (try? rows("SELECT count(*) AS n FROM sqlite_master")) != nil else {
            close()
            throw Failure.notAllowed
        }
    }

    deinit { close() }

    private func close() {
        if let db { sqlite3_close_v2(db) }
        db = nil
        if let copy { try? FileManager.default.removeItem(at: copy) }
        copy = nil
    }

    /// Every row of `sql`, with `arguments` bound in order (Int, Int64, Double, String).
    func rows(_ sql: String, _ arguments: [Any] = []) throws -> [Row] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw Failure.query(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, argument) in arguments.enumerated() {
            let position = Int32(index + 1)
            switch argument {
            case let value as Int: sqlite3_bind_int64(statement, position, Int64(value))
            case let value as Int64: sqlite3_bind_int64(statement, position, value)
            case let value as Double: sqlite3_bind_double(statement, position, value)
            case let value as String: sqlite3_bind_text(statement, position, value, -1, transient)
            default: sqlite3_bind_null(statement, position)
            }
        }
        var result: [Row] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw Failure.query(String(cString: sqlite3_errmsg(db))) }
            var values: [String: Value] = [:]
            for column in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, column))
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: values[name] = .int(sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT: values[name] = .double(sqlite3_column_double(statement, column))
                case SQLITE_TEXT: values[name] = .text(String(cString: sqlite3_column_text(statement, column)))
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, column))
                    values[name] = .blob(count > 0 ? Data(bytes: sqlite3_column_blob(statement, column), count: count) : Data())
                default: values[name] = .null
                }
            }
            result.append(Row(values: values))
        }
        return result
    }

    /// Whether `table` has `column` (schemas differ between macOS versions).
    func has(_ table: String, _ column: String) -> Bool {
        ((try? rows("PRAGMA table_info(\(table))")) ?? []).contains { $0.string("name") == column }
    }
}

/// Full Disk Access: what Messages, Mail, Safari and Notes need. Checking it never shows a prompt (those folders are
/// refused quietly, unlike Desktop or another app's data).
public enum FullDiskAccess {
    public static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    public static var granted: Bool {
        for path in ["\(home)/Library/Messages/chat.db", "\(home)/Library/Safari/History.db"] {
            let fd = open(path, O_RDONLY)
            if fd >= 0 { Darwin.close(fd); return true }
        }
        return (try? FileManager.default.contentsOfDirectory(atPath: "\(home)/Library/Mail")) != nil
    }
}
