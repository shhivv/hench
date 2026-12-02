import Darwin
import XCTest
@testable import MacSystem

final class UnlistedAppTests: XCTestCase {
    func testAnExecutableIsNamedByTheBundleItIsIn() {
        let calculator = RunningApps.executable("/System/Applications/Calculator.app/Contents/MacOS/Calculator")
        XCTAssertEqual(calculator.bundleID, "com.apple.calculator")
        XCTAssertEqual(calculator.bundlePath, "/System/Applications/Calculator.app")
        let script = RunningApps.executable("/usr/local/bin/python3.12")
        XCTAssertEqual(script.name, "python3.12")
        XCTAssertNil(script.bundleID)
    }

    func testAProcessWithoutWindowsIsNotAnApp() {
        XCTAssertNil(RunningApps.unlisted(getpid()), "the test runner has no windows")
        XCTAssertNil(RunningApps.unlisted(999_999))
    }
}
