import Foundation
import HostKit
import XCTest
@testable import MacData

/// Keeps every entry a module records, for assertions.
final class RecordingLedger: LedgerRecorder, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [LedgerEntry] = []

    func record(_ entry: LedgerEntry) { lock.withLock { recorded.append(entry) } }
    var entries: [LedgerEntry] { lock.withLock { recorded } }
}

/// A fresh temporary directory, removed when the test ends.
func makeTemporaryDirectory(_ test: XCTestCase) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("thirdhand-macdata-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
}

func XCTAssertHostError<T>(_ code: HostError.Code, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> T) {
    XCTAssertThrowsError(try body(), file: file, line: line) { error in
        XCTAssertEqual((error as? HostError)?.code, code, "\(error)", file: file, line: line)
    }
}

func assertHostError<T>(_ code: HostError.Code, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> T) async {
    do {
        _ = try await body()
        XCTFail("Expected \(code.rawValue)", file: file, line: line)
    } catch {
        XCTAssertEqual((error as? HostError)?.code, code, "\(error)", file: file, line: line)
    }
}

/// Whether a pid no longer runs. A killed process may sit as a zombie until launchd reaps it; that counts
/// as gone, and the wait for it is short and bounded.
func processIsGone(_ pid: pid_t, within seconds: Double = 2) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while ProcessGroup.isLive(pid) && Date() < deadline { usleep(20_000) }
    return !ProcessGroup.isLive(pid)
}

var liveTestsEnabled: Bool { ProcessInfo.processInfo.environment["THIRDHAND_LIVE"] == "1" }
