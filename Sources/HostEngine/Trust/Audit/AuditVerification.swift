import Foundation
import HostKit

/// The result of checking the audit log's hash chain.
public struct AuditVerification: Codable, Hashable, Sendable {
    /// One thing wrong with the log, and where.
    public struct Problem: Codable, Hashable, Sendable {
        /// What kind of tampering or damage was found.
        public enum Kind: String, Codable, Sendable {
            /// A line that is not a record.
            case unreadable
            /// The record's content no longer matches its hash.
            case edited
            /// `prev` is not the hash of the record before: one was removed, inserted or moved.
            case brokenLink = "broken_link"
            /// Sequence numbers skip or repeat.
            case sequence
            /// Records the head file remembers are missing from the end.
            case truncated
        }

        public var kind: Kind
        public var file: String
        /// 1-based line in `file`; 0 for problems with the log as a whole.
        public var line: Int
        public var message: String
    }

    public var ok: Bool { problems.isEmpty }
    public var records: Int
    public var files: Int
    public var problems: [Problem]
}

public extension AuditLog {
    /// Walk every file in order and check each record's hash, its link to the one before, its sequence number,
    /// and that the end matches the head file.
    func verify() -> AuditVerification {
        var problems: [AuditVerification.Problem] = []
        var expectedPrev = AuditRecord.genesis
        var expectedSeq = 0
        var count = 0
        var lastSeen: AuditRecord?
        var headRecordHash: String?
        let head = readHead()
        let files = self.files
        for file in files {
            let name = file.lastPathComponent
            let lines = (try? JSONLinesFile.lines(file)) ?? []
            for (index, raw) in lines.enumerated() {
                let lineNumber = index + 1
                guard let object = (try? JSONDecoder().decode(JSONValue.self, from: raw))?.objectValue,
                      let record = try? JSONDecoder().decode(AuditRecord.self, from: raw) else {
                    problems.append(.init(kind: .unreadable, file: name, line: lineNumber, message: "Not an audit record"))
                    continue
                }
                count += 1
                if AuditRecord.chainHash(prev: record.prev, object: object) != record.hash {
                    problems.append(.init(kind: .edited, file: name, line: lineNumber, message: "Record \(record.seq) does not match its hash"))
                }
                if record.prev != expectedPrev {
                    problems.append(.init(kind: .brokenLink, file: name, line: lineNumber,
                                          message: "Record \(record.seq) does not follow the record before it"))
                }
                if record.seq != expectedSeq {
                    problems.append(.init(kind: .sequence, file: name, line: lineNumber,
                                          message: "Expected record \(expectedSeq), found \(record.seq)"))
                }
                expectedPrev = record.hash
                expectedSeq = record.seq + 1
                lastSeen = record
                if record.seq == head?.seq { headRecordHash = record.hash }
            }
        }
        if let head {
            // The head is written after each record, so the log may run one past it, never short of it.
            if (lastSeen?.seq ?? -1) < head.seq {
                problems.append(.init(kind: .truncated, file: AuditLog.headName, line: 0,
                                      message: "Records after \(lastSeen?.seq ?? -1) up to \(head.seq) are missing"))
            } else if headRecordHash != head.hash {
                problems.append(.init(kind: .edited, file: AuditLog.headName, line: 0, message: "Record \(head.seq) is not the one the head remembers"))
            }
        }
        return AuditVerification(records: count, files: files.count, problems: problems)
    }
}
