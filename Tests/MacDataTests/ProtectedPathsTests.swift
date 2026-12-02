import Foundation
import HostKit
import XCTest
@testable import MacData

final class ProtectedPathsTests: XCTestCase {
    let rules = ProtectedPaths.standard
    let home = PathResolver.home

    func testSecretsAreNeitherReadNorWritten() {
        for path in ["~/Library/Keychains/login.keychain-db", home + "/Library/Application Support/com.apple.TCC/TCC.db",
                     "/Library/Application Support/com.apple.TCC/TCC.db", "~/.ssh/id_ed25519", "/Library/Keychains/System.keychain"] {
            XCTAssertHostError(.policyDenied) { try rules.check(path, .read) }
            XCTAssertHostError(.policyDenied) { try rules.check(path, .write) }
        }
    }

    func testSystemLocationsAreReadOnly() throws {
        XCTAssertNoThrow(try rules.check("/System/Library/CoreServices/SystemVersion.plist", .read))
        XCTAssertHostError(.policyDenied) { try rules.check("/System/Library/new-file", .write) }
        XCTAssertHostError(.policyDenied) { try rules.check("/usr/bin/new-tool", .write) }
        XCTAssertHostError(.policyDenied) { try rules.check("/etc/hosts", .write) }
        XCTAssertNoThrow(try rules.check("/usr/local/bin/new-tool", .write))
        XCTAssertHostError(.policyDenied) { try rules.check("~/Library/Application Support/Third Hand/backups/x", .write) }
    }

    func testCaseFirmlinksAndDotDotDoNotSlipPast() {
        XCTAssertHostError(.policyDenied) { try rules.check("/SYSTEM/library/x", .write) }
        XCTAssertHostError(.policyDenied) { try rules.check("/System/Volumes/Data" + home + "/Library/Keychains/x", .read) }
        XCTAssertHostError(.policyDenied) { try rules.check(home + "/Documents/../Library/Keychains/x", .read) }
        XCTAssertHostError(.policyDenied) { try rules.check("/private/tmp/../../System/x", .write) }
    }

    func testSymlinksAreFollowedIncludingDanglingOnes() throws {
        let directory = try makeTemporaryDirectory(self)
        let link = directory.appendingPathComponent("keys")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: home + "/Library/Keychains")
        XCTAssertHostError(.policyDenied) { try rules.check(link.path + "/login.keychain-db", .read) }
        let dangling = directory.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(atPath: dangling.path, withDestinationPath: home + "/.ssh/not-there-yet")
        XCTAssertHostError(.policyDenied) { try rules.check(dangling.path, .write) }
        // Moving or trashing the link itself does not touch what it points to.
        XCTAssertNoThrow(try rules.check(dangling.path, .write, followFinal: false))
    }

    func testOrdinaryPathsResolveAndRelativeOnesAreRefused() throws {
        let directory = try makeTemporaryDirectory(self)
        let canonical = try rules.check(directory.path + "/new/file.txt", .write)
        XCTAssertTrue(canonical.hasPrefix("/private/var/") || canonical.hasPrefix("/var/"), canonical)
        XCTAssertTrue(canonical.hasSuffix("/new/file.txt"))
        XCTAssertHostError(.invalidArguments) { try rules.check("relative/path", .read) }
        XCTAssertEqual(try PathResolver.absolute("~/x"), home + "/x")
    }

    func testRulesCanBeAdded() throws {
        let directory = try makeTemporaryDirectory(self)
        let stricter = rules.adding(directory.path, .readOnly, reason: "test")
        XCTAssertNoThrow(try stricter.check(directory.path + "/a", .read))
        XCTAssertHostError(.policyDenied) { try stricter.check(directory.path + "/a", .write) }
    }
}
