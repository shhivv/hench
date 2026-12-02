import XCTest
@testable import MacSystem

final class MacSystemSmokeTests: XCTestCase {
    func testModuleLoads() {}
}

final class RunningAppsAliveTests: XCTestCase {
    func testOnlyLiveProcessesCount() throws {
        XCTAssertTrue(RunningApps.isAlive(getpid()))
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        XCTAssertFalse(RunningApps.isAlive(child.processIdentifier), "an exited (reaped) child is gone")
        XCTAssertFalse(RunningApps.isAlive(99_999_999))
    }
}
