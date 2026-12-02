import Foundation
import HostKit

/// The append-only, hash-chained audit log: one JSONL file per UTC day, the chain carried across files,
/// every record redacted. A small head file remembers the last record, so cutting records off the end shows.
public final class AuditLog: @unchecked Sendable {
    public let directory: URL

    struct State {
        var lastSeq = -1
        var lastHash = AuditRecord.genesis
    }

    private let state: Locked<State>
    private let clock: @Sendable () -> Date
    private let exporter: AuditExporter?
    private let log = HostLog.logger("engine")

    static let headName = "audit.head"
    static let cursorName = "export.cursor"

    /// Open (or start) the log in `directory`. `exportCommand` receives new records on stdin; `clock` is for tests.
    public init(directory: URL, exportCommand: [String]? = nil, clock: @escaping @Sendable () -> Date = { Date() }) throws {
        self.directory = directory
        self.clock = clock
        try HostPaths.ensureDirectory(directory)
        var state = State()
        if let newest = AuditLog.files(in: directory).last {
            try JSONLinesFile.repairTail(newest)
            if let last = try AuditLog.decodeLines(newest).last {
                state.lastSeq = last.record.seq
                state.lastHash = last.record.hash
            }
        }
        self.state = Locked(state)
        if let exportCommand, !exportCommand.isEmpty {
            let cursorURL = directory.appendingPathComponent(AuditLog.cursorName)
            let exported = AuditExporter.readCursor(cursorURL)
            let backlog = (try? AuditLog.allLines(in: directory).filter { $0.record.seq > exported }) ?? []
            exporter = AuditExporter(command: exportCommand, cursorURL: cursorURL, backlog: backlog.map { ($0.record.seq, $0.raw) })
        } else {
            exporter = nil
        }
    }

    /// The log's files, oldest first.
    public var files: [URL] { AuditLog.files(in: directory) }

    /// Append one event, redacted with `secrets`, chained to the record before it.
    @discardableResult
    public func append(_ event: AuditEvent, secrets: [String] = []) throws -> AuditRecord {
        let now = clock()
        let line: Data
        let record: AuditRecord = try state.withLock { state in
            func clean(_ text: String?) -> String? { text.map { Redaction.redact($0, secrets: secrets) } }
            var record = AuditRecord(
                seq: state.lastSeq + 1, time: AuditLog.timestamp(now), task: clean(event.task), caller: clean(event.caller),
                op: Redaction.redact(event.op, secrets: secrets), target: clean(event.target), decision: event.decision,
                channel: event.channel, status: event.status, errorCode: event.errorCode,
                detail: event.detail.map { Redaction.redact($0, secrets: secrets) }, prev: state.lastHash, hash: ""
            )
            guard let object = try JSONValue.encode(record).objectValue else { throw HostError.internalError("Unencodable audit record") }
            record.hash = AuditRecord.chainHash(prev: state.lastHash, object: object)
            let url = directory.appendingPathComponent(AuditLog.fileName(for: now))
            var data = try JSONLinesFile.encoder().encode(record)
            data.append(0x0A)
            try JSONLinesFile.appendRaw(data, to: url)
            state.lastSeq = record.seq
            state.lastHash = record.hash
            writeHead(record)
            return record
        }
        line = try JSONLinesFile.encoder().encode(record)
        exporter?.enqueue(seq: record.seq, line: line)
        return record
    }

    /// Every record, oldest first.
    public func records() throws -> [AuditRecord] {
        try AuditLog.allLines(in: directory).map(\.record)
    }

    /// Copy the whole log, chain fields included, to one JSONL file the customer's tools can verify.
    @discardableResult
    public func export(to url: URL) throws -> Int {
        let lines = try AuditLog.allLines(in: directory)
        var data = Data()
        for line in lines {
            data.append(line.raw)
            data.append(0x0A)
        }
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return lines.count
    }

    /// Send any records the export command has not yet received, and wait for it.
    public func flushExport() {
        exporter?.flush()
    }

    // MARK: Files

    static func files(in directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix("audit-") && $0.hasSuffix(".jsonl") }.sorted().map { directory.appendingPathComponent($0) }
    }

    static func fileName(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "audit-%04d-%02d-%02d.jsonl", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    struct Line {
        var record: AuditRecord
        var object: [String: JSONValue]
        var raw: Data
    }

    static func decodeLines(_ url: URL) throws -> [Line] {
        try JSONLinesFile.lines(url).compactMap { raw in
            guard let record = try? JSONDecoder().decode(AuditRecord.self, from: raw),
                  let object = try? JSONDecoder().decode(JSONValue.self, from: raw).objectValue else { return nil }
            return Line(record: record, object: object, raw: raw)
        }
    }

    static func allLines(in directory: URL) throws -> [Line] {
        try files(in: directory).flatMap(decodeLines)
    }

    // MARK: Head

    struct Head: Codable {
        var seq: Int
        var hash: String
    }

    private func writeHead(_ record: AuditRecord) {
        do {
            let data = try JSONEncoder().encode(Head(seq: record.seq, hash: record.hash))
            try data.write(to: directory.appendingPathComponent(AuditLog.headName), options: [.atomic])
        } catch {
            log.error("Could not update the audit head: \(String(describing: error), privacy: .public)")
        }
    }

    func readHead() -> Head? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(AuditLog.headName)) else { return nil }
        return try? JSONDecoder().decode(Head.self, from: data)
    }
}
