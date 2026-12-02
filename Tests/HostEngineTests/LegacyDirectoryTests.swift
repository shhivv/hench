import Foundation
import XCTest
@testable import HostEngine

/// The app was called Third Hand; its state moves to Aero once, and never over state Aero already has.
final class LegacyDirectoryTests: XCTestCase {
    var base: URL!
    var aero: URL { base.appendingPathComponent("Aero") }
    var legacy: URL { base.appendingPathComponent("Third Hand") }

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: legacy.appendingPathComponent("Host"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacy.appendingPathComponent("audit"), withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: legacy.appendingPathComponent("threads.json"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    func testStateMovesOnceAndTheDeadSocketDirectoryGoes() {
        XCTAssertTrue(HostPaths.adoptLegacyDirectory(in: aero, oldCopyRunning: { false }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: aero.appendingPathComponent("threads.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: aero.appendingPathComponent("audit").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: aero.appendingPathComponent("Host").path))
        XCTAssertFalse(HostPaths.adoptLegacyDirectory(in: aero, oldCopyRunning: { false }), "only once")
    }

    func testNothingMovesWhileTheOldAppRunsOrOverExistingState() throws {
        XCTAssertFalse(HostPaths.adoptLegacyDirectory(in: aero, oldCopyRunning: { true }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
        try FileManager.default.createDirectory(at: aero, withIntermediateDirectories: true)
        XCTAssertFalse(HostPaths.adoptLegacyDirectory(in: aero, oldCopyRunning: { false }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("threads.json").path))
    }
}
