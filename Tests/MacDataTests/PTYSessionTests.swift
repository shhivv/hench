import Darwin
import Foundation
import HostKit
import XCTest
@testable import MacData

final class PTYSessionTests: XCTestCase {
    func testEchoRoundTrip() async throws {
        let ledger = RecordingLedger()
        let session = try PTYSession(.argv(["/bin/cat"]), ledger: ledger)
        try await session.write("hello pty\n")
        // The terminal echoes the line, then cat prints it back.
        let echoed = try await session.read(until: "hello pty", timeout: .seconds(5))
        XCTAssertTrue(echoed.hasSuffix("hello pty"))
        let printed = try await session.read(until: "hello pty", timeout: .seconds(5))
        XCTAssertTrue(printed.hasSuffix("hello pty"))
        XCTAssertEqual(ledger.entries.first?.undo, .terminateProcess(pid: session.pid))
        let ended = await session.close()
        XCTAssertTrue(ended.wasRunning)
        XCTAssertFalse(session.isRunning)
    }

    func testChildHasAControllingTerminalOfTheRequestedSize() async throws {
        let script = "test -t 0 && echo IS-TTY; (echo CTTY-OK > /dev/tty); stty size"
        let session = try PTYSession(.argv(["/bin/sh", "-c", script]), columns: 100, rows: 30)
        _ = try await session.read(until: "IS-TTY", timeout: .seconds(5))
        _ = try await session.read(until: "CTTY-OK", timeout: .seconds(5))
        _ = try await session.read(until: "30 100", timeout: .seconds(5))
        await session.close()
    }

    func testResizeReachesTheProgram() async throws {
        let session = try PTYSession(.argv(["/bin/sh"]), columns: 80, rows: 24)
        try session.resize(columns: 132, rows: 50)
        // The quotes keep the terminal's echo of this line from matching the marker.
        try await session.write("stty size; echo DO''NE\n")
        let output = try await session.read(until: "DONE\r\n", timeout: .seconds(5))
        XCTAssertTrue(output.contains("50 132"), output)
        await session.close()
    }

    func testReadingPastExitReportsTheProgramEnded() async throws {
        let session = try PTYSession(.argv(["/bin/echo", "bye"]))
        _ = try await session.read(until: "bye", timeout: .seconds(5))
        do {
            _ = try await session.read(until: "never printed", timeout: .seconds(5))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? HostError)?.code, .appNotRunning)
        }
        await session.close()
    }
}
