import Foundation
import HostKit
import XCTest
@testable import HostEngine

/// A clock tests move by hand.
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_798_000_000)) { current = start }

    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func advance(days: Double = 0, seconds: Double = 0) {
        lock.lock(); defer { lock.unlock() }
        current = current.addingTimeInterval(days * 86_400 + seconds)
    }
}

final class AuditLogTests: XCTestCase {
    var dir: TemporaryDirectory!
    let clock = FakeClock()

    override func setUp() { dir = TemporaryDirectory("audit") }
    override func tearDown() { dir.remove() }

    private func makeLog(command: [String]? = nil) throws -> AuditLog {
        let clock = self.clock
        return try AuditLog(directory: dir.url, exportCommand: command, clock: { clock.now })
    }

    private func event(_ n: Int, status: String = "done") -> AuditEvent {
        AuditEvent(task: "task-1", caller: "local", op: "act", target: "com.apple.TextEdit", decision: "allow",
                   channel: "accessibility/ax.press", status: status, detail: ["n": .number(Double(n))])
    }

    /// Three days of records: 2, 2 and 1.
    private func threeDays(_ log: AuditLog) throws {
        try log.append(event(0)); try log.append(event(1))
        clock.advance(days: 1)
        try log.append(event(2)); try log.append(event(3))
        clock.advance(days: 1)
        try log.append(event(4))
    }

    private func lines(_ url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    private func writeLines(_ lines: [String], to url: URL) throws {
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func kinds(_ log: AuditLog) -> Set<AuditVerification.Problem.Kind> {
        Set(log.verify().problems.map(\.kind))
    }

    // MARK: Chain

    func testRecordsAreChainedFromGenesis() throws {
        let log = try makeLog()
        for n in 0..<5 { try log.append(event(n)) }
        let records = try log.records()
        XCTAssertEqual(records.map(\.seq), [0, 1, 2, 3, 4])
        XCTAssertEqual(records[0].prev, AuditRecord.genesis)
        for (earlier, later) in zip(records, records.dropFirst()) { XCTAssertEqual(later.prev, earlier.hash) }
        XCTAssertEqual(records[0].op, "act")
        XCTAssertEqual(records[0].channel, "accessibility/ax.press")
        XCTAssertTrue(records[0].time.hasSuffix("Z"))
        let verification = log.verify()
        XCTAssertTrue(verification.ok, "\(verification.problems)")
        XCTAssertEqual(verification.records, 5)
    }

    func testRecordsAreRedacted() throws {
        let log = try makeLog()
        try log.append(AuditEvent(task: "t", op: "type_text", target: "Password field", status: "done",
                                  detail: ["text": "pw=hunter2", "nested": ["hunter2"]]), secrets: ["hunter2"])
        let text = try String(contentsOf: log.files[0], encoding: .utf8)
        XCTAssertFalse(text.contains("hunter2"))
        XCTAssertEqual(try log.records()[0].detail?["text"], "pw=[secret]")
        XCTAssertTrue(log.verify().ok)
    }

    func testDailyRotationCarriesTheChain() throws {
        let log = try makeLog()
        try threeDays(log)
        XCTAssertEqual(log.files.count, 3)
        let first = try AuditLog.decodeLines(log.files[0]).map(\.record)
        let second = try AuditLog.decodeLines(log.files[1]).map(\.record)
        XCTAssertEqual(second[0].prev, first.last?.hash)
        XCTAssertEqual(log.files.map(\.lastPathComponent), ["audit-2026-12-23.jsonl", "audit-2026-12-24.jsonl", "audit-2026-12-25.jsonl"])
        XCTAssertTrue(log.verify().ok)
    }

    func testReopeningContinuesTheChainAfterACrash() throws {
        try threeDays(try makeLog())
        // An interrupted write leaves half a line.
        let newest = try XCTUnwrap(AuditLog.files(in: dir.url).last)
        let handle = try FileHandle(forWritingTo: newest)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"seq":5,"op":"ac"#.utf8))
        try handle.close()

        let reopened = try makeLog()
        try reopened.append(event(5))
        XCTAssertEqual(try reopened.records().map(\.seq), [0, 1, 2, 3, 4, 5])
        XCTAssertTrue(reopened.verify().ok, "\(reopened.verify().problems)")
    }

    // MARK: Tampering

    func testAnEditInARotatedFileIsDetected() throws {
        let log = try makeLog()
        try threeDays(log)
        let file = log.files[1]
        var content = try lines(file)
        content[0] = content[0].replacingOccurrences(of: #""status":"done""#, with: #""status":"refused""#)
        try writeLines(content, to: file)
        let problems = log.verify().problems
        XCTAssertEqual(problems.map(\.kind), [.edited])
        XCTAssertEqual(problems.first?.file, file.lastPathComponent)
        XCTAssertEqual(problems.first?.line, 1)
    }

    func testAnEditWithARecomputedHashBreaksTheNextLink() throws {
        let log = try makeLog()
        try threeDays(log)
        let file = log.files[0]
        var content = try lines(file)
        var object = try XCTUnwrap(JSONValue.parse(content[1]).objectValue)
        object["status"] = "refused"
        object["hash"] = .string(AuditRecord.chainHash(prev: object["prev"]!.stringValue!, object: object))
        content[1] = JSONValue.object(object).jsonString()
        try writeLines(content, to: file)
        // The forged record checks out on its own; the next file's first record no longer follows it.
        let problems = log.verify().problems
        XCTAssertEqual(problems.map(\.kind), [.brokenLink])
        XCTAssertEqual(problems.first?.file, log.files[1].lastPathComponent)
    }

    func testAnAddedFieldIsDetected() throws {
        let log = try makeLog()
        try threeDays(log)
        let file = log.files[2]
        var content = try lines(file)
        content[0] = content[0].replacingOccurrences(of: #""op":"act""#, with: #""note":"benign","op":"act""#)
        try writeLines(content, to: file)
        XCTAssertEqual(kinds(log), [.edited])
    }

    func testADeletedRecordIsDetected() throws {
        let log = try makeLog()
        try threeDays(log)
        let file = log.files[1]
        try writeLines(Array(try lines(file).dropFirst()), to: file)
        XCTAssertEqual(kinds(log), [.brokenLink, .sequence])
    }

    func testReorderedRecordsAreDetected() throws {
        let log = try makeLog()
        try threeDays(log)
        let file = log.files[0]
        try writeLines(try lines(file).reversed(), to: file)
        XCTAssertTrue(kinds(log).isSuperset(of: [.brokenLink, .sequence]))
    }

    func testRecordsMovedAcrossFilesAreDetected() throws {
        let log = try makeLog()
        try threeDays(log)
        let first = try lines(log.files[0]), second = try lines(log.files[1])
        try writeLines([first[0], second[0]], to: log.files[0])
        try writeLines([first[1], second[1]], to: log.files[1])
        XCTAssertTrue(kinds(log).contains(.brokenLink))
    }

    func testADeletedFileIsDetected() throws {
        let log = try makeLog()
        try threeDays(log)
        try FileManager.default.removeItem(at: log.files[1])
        XCTAssertEqual(kinds(log), [.brokenLink, .sequence])
        try FileManager.default.removeItem(at: log.files[0])
        XCTAssertTrue(kinds(log).contains(.brokenLink), "the first record must follow genesis")
    }

    func testCuttingRecordsOffTheEndIsDetected() throws {
        let log = try makeLog()
        try threeDays(log)
        try FileManager.default.removeItem(at: log.files[2])
        let problems = log.verify().problems
        XCTAssertEqual(problems.map(\.kind), [.truncated])
    }

    func testAGarbageLineIsReported() throws {
        let log = try makeLog()
        try threeDays(log)
        var content = try lines(log.files[0])
        content.insert("not json", at: 1)
        try writeLines(content, to: log.files[0])
        XCTAssertEqual(kinds(log), [.unreadable])
    }

    // MARK: Export

    func testExportCopiesTheWholeChain() throws {
        let log = try makeLog()
        try threeDays(log)
        let out = dir.path("export.jsonl")
        XCTAssertEqual(try log.export(to: out), 5)
        let exported = try lines(out).map { try JSONValue.parse($0) }
        XCTAssertEqual(exported.compactMap { $0["seq"]?.intValue }, [0, 1, 2, 3, 4])
        XCTAssertNotNil(exported[0]["hash"])
        XCTAssertNotNil(exported[0]["prev"])
    }

    func testTheExportCommandReceivesNewRecordsOnce() throws {
        let sink = dir.path("siem.jsonl")
        let command = ["/bin/sh", "-c", "cat >> '\(sink.path)'"]
        let log = try makeLog(command: command)
        for n in 0..<3 { try log.append(event(n)) }
        log.flushExport()
        XCTAssertEqual(try lines(sink).count, 3)
        XCTAssertEqual(AuditExporter.readCursor(dir.path(AuditLog.cursorName)), 2)

        // A restart sends nothing twice, then carries on.
        let reopened = try makeLog(command: command)
        reopened.flushExport()
        try reopened.append(event(3))
        reopened.flushExport()
        let seqs = try lines(sink).compactMap { try JSONValue.parse($0)["seq"]?.intValue }
        XCTAssertEqual(seqs, [0, 1, 2, 3])
    }

    func testAFailedExportIsSentAgainLater() throws {
        let failing = try makeLog(command: ["/bin/sh", "-c", "cat > /dev/null; exit 3"])
        try failing.append(event(0))
        try failing.append(event(1))
        failing.flushExport()
        XCTAssertEqual(AuditExporter.readCursor(dir.path(AuditLog.cursorName)), -1)

        let sink = dir.path("siem.jsonl")
        let working = try makeLog(command: ["/bin/sh", "-c", "cat >> '\(sink.path)'"])
        working.flushExport()
        XCTAssertEqual(try lines(sink).count, 2)
    }

    func testAnExportCommandThatIgnoresStdinDoesNotKillTheHost() throws {
        let log = try makeLog(command: ["/usr/bin/true"])
        // Larger than a pipe buffer, so the write meets a closed pipe.
        for n in 0..<400 { try log.append(AuditEvent(op: "act", detail: ["n": .number(Double(n)), "pad": .string(String(repeating: "x", count: 400))])) }
        log.flushExport()
        XCTAssertTrue(log.verify().ok)
    }
}
