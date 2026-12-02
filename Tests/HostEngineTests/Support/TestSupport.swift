import Foundation
import HostKit
import XCTest
@testable import HostEngine

/// A private temporary directory per test, removed afterwards, so no test touches Application Support.
final class TemporaryDirectory {
    let url: URL

    init(_ label: String = "test") {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("thirdhand-\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func path(_ name: String) -> URL { url.appendingPathComponent(name) }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

/// Collects values from concurrent closures, for fakes.
final class Recorder<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Value] = []

    func append(_ value: Value) {
        lock.lock(); defer { lock.unlock() }
        items.append(value)
    }

    var values: [Value] {
        lock.lock(); defer { lock.unlock() }
        return items
    }
}

extension XCTestCase {
    /// Polls `condition` until it holds or `timeout` passes; for state that settles on another task.
    func waitUntil(timeout: TimeInterval = 2, _ message: String = "condition", _ condition: () async -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Timed out waiting for \(message)")
    }
}
