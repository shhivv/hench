import Foundation
import XCTest
@testable import AeroLink

final class AeroHomeTests: XCTestCase {
    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    func testTheOldFolderMovesToTheNewNameWithWhatItHolds() throws {
        let home = try makeHome()
        let old = home.appendingPathComponent("Aero/memory", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("likes tea".utf8).write(to: old.appendingPathComponent("me.md"))

        XCTAssertTrue(AeroHome.moveFromOldName(home: home))
        let moved = home.appendingPathComponent("Hench/memory/me.md")
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "likes tea")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("Aero").path))
    }

    func testNothingMovesWhenTheNewFolderExistsOrThereIsNoOldOne() throws {
        let home = try makeHome()
        XCTAssertFalse(AeroHome.moveFromOldName(home: home), "no old folder")

        try FileManager.default.createDirectory(at: home.appendingPathComponent("Aero"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Hench"), withIntermediateDirectories: true)
        XCTAssertFalse(AeroHome.moveFromOldName(home: home), "both exist: neither is touched")
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("Aero").path))
    }

    func testTheFolderIsCalledHench() {
        XCTAssertEqual(AeroHome().root.lastPathComponent, "Hench")
    }
}
