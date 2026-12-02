import Darwin
import Foundation
import HostKit
import XCTest
@testable import MacData

final class ShellTests: XCTestCase {
    let shell = Shell(killGrace: .milliseconds(500))
    let awkward = ["a b", "$HOME", "it's", "\"quoted\"", ";echo injected", "*", "back\\slash", "", "tab\there", "ünïcødé"]

    func testArgvReachesTheProgramVerbatim() async throws {
        let result = try await shell.run(["/usr/bin/printf", "%s|"] + awkward)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout, awkward.map { $0 + "|" }.joined())
    }

    func testQuotedCommandLineRunsTheSameVector() async throws {
        let line = "printf '%s|' " + ShellCommand.join(awkward)
        let result = try await shell.run(.argv(["/bin/zsh", "-fc", line]))
        XCTAssertEqual(result.stdout, awkward.map { $0 + "|" }.joined())
        XCTAssertEqual(ShellCommand.quote("plain-word_1.txt"), "plain-word_1.txt")
        XCTAssertEqual(ShellCommand.quote("it's"), "'it'\\''s'")
        XCTAssertEqual(ShellCommand.quote(""), "''")
    }

    func testLoginShellRunsOnlyWhenAsked() async throws {
        XCTAssertEqual(ShellCommand.loginShell("echo hi").argv, ["/bin/zsh", "-lc", "echo hi"])
        XCTAssertEqual(ShellCommand.argv(["echo", "hi"]).argv, ["echo", "hi"])
        let result = try await shell.run(.loginShell("echo login-ok"), timeout: .seconds(30))
        XCTAssertTrue(result.stdout.hasSuffix("login-ok\n"), result.stdout)
    }

    func testEnvironmentIsScrubbed() throws {
        let host = [
            "PATH": "/usr/bin:/bin", "HOME": "/Users/test", "LANG": "en_US.UTF-8", "LC_ALL": "C", "GITHUB_TOKEN": "t",
            "OPENAI_API_KEY": "k", "AWS_SECRET_ACCESS_KEY": "s", "SSH_AUTH_SOCK": "/tmp/agent", "RANDOM_SETTING": "r",
        ]
        let scrubbed = try ShellEnvironment.make(host: host)
        XCTAssertEqual(scrubbed["HOME"], "/Users/test")
        XCTAssertEqual(scrubbed["LC_ALL"], "C")
        XCTAssertTrue(scrubbed["PATH"]!.hasPrefix("/usr/bin:/bin:"), "standard directories are appended")
        for name in ["GITHUB_TOKEN", "OPENAI_API_KEY", "AWS_SECRET_ACCESS_KEY", "SSH_AUTH_SOCK", "RANDOM_SETTING"] {
            XCTAssertNil(scrubbed[name], name)
        }
        let passed = try ShellEnvironment.make(host: host, inherit: ["RANDOM_SETTING"], explicit: ["GITHUB_TOKEN": "given"])
        XCTAssertEqual(passed["GITHUB_TOKEN"], "given")
        XCTAssertEqual(passed["RANDOM_SETTING"], "r")
        XCTAssertHostError(.invalidArguments) { try ShellEnvironment.make(host: host, explicit: ["A=B": "x"]) }
    }

    func testHostSecretsDoNotReachChildren() async throws {
        setenv("THIRDHAND_TEST_TOKEN", "do-not-leak", 1)
        defer { unsetenv("THIRDHAND_TEST_TOKEN") }
        let scrubbed = try await shell.run(["/usr/bin/env"])
        XCTAssertFalse(scrubbed.stdout.contains("do-not-leak"))
        let explicit = try await shell.run(["/usr/bin/env"], env: ["THIRDHAND_TEST_TOKEN": "given"])
        XCTAssertTrue(explicit.stdout.contains("THIRDHAND_TEST_TOKEN=given"))
    }

    func testOutputLimitsTruncateEachStream() async throws {
        let script = "head -c 100000 /dev/zero | tr '\\0' a; head -c 5000 /dev/zero | tr '\\0' b >&2"
        let result = try await shell.run(.argv(["/bin/sh", "-c", script]), outputLimit: 1000)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout, String(repeating: "a", count: 1000))
        XCTAssertEqual(result.stderr, String(repeating: "b", count: 1000))
        XCTAssertTrue(result.stdoutTruncated)
        XCTAssertTrue(result.stderrTruncated)
        XCTAssertEqual(result.stdoutBytes, 100_000)
        XCTAssertEqual(result.stderrBytes, 5000)
    }

    func testStdinExitCodeAndStderr() async throws {
        let counted = try await shell.run(["/usr/bin/wc", "-c"], stdin: Data("hello".utf8))
        XCTAssertEqual(counted.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "5")
        let failed = try await shell.run(.argv(["/bin/sh", "-c", "echo oops >&2; exit 3"]))
        XCTAssertEqual(failed.exitCode, 3)
        XCTAssertEqual(failed.stderr, "oops\n")
        XCTAssertFalse(failed.succeeded)
    }

    func testBareNamesAreFoundOnPathAndMissingOnesFail() async throws {
        let result = try await shell.run(["echo", "found"])
        XCTAssertEqual(result.stdout, "found\n")
        await assertHostError(.notFound) { try await self.shell.run(["thirdhand-no-such-tool"]) }
    }

    func testTimeoutKillsTheWholeProcessGroup() async throws {
        let script = "sleep 60 & echo $!; sleep 60 & echo $!; wait"
        let result = try await shell.run(.argv(["/bin/sh", "-c", script]), timeout: .seconds(1))
        XCTAssertTrue(result.timedOut)
        XCTAssertNil(result.exitCode)
        XCTAssertEqual(result.signal, SIGTERM)
        XCTAssertLessThan(result.elapsedMs, 10_000)
        let children = result.stdout.split(separator: "\n").compactMap { pid_t($0) }
        XCTAssertEqual(children.count, 2)
        for child in children { XCTAssertTrue(processIsGone(child), "sleep \(child) survived") }
    }

    func testTimeoutEscalatesToSIGKILLForChildrenIgnoringSIGTERM() async throws {
        let script = "trap '' TERM; sleep 60 & echo $!; wait"
        let result = try await shell.run(.argv(["/bin/sh", "-c", script]), timeout: .milliseconds(500))
        XCTAssertTrue(result.timedOut)
        XCTAssertEqual(result.signal, SIGKILL)
        let children = result.stdout.split(separator: "\n").compactMap { pid_t($0) }
        XCTAssertEqual(children.count, 1)
        for child in children { XCTAssertTrue(processIsGone(child), "sleep \(child) survived") }
    }

    func testStragglersAreEndedWhenTheLeaderExits() async throws {
        let detached = try await shell.run(.argv(["/bin/sh", "-c", "sleep 60 >/dev/null 2>&1 & echo $!"]))
        XCTAssertEqual(detached.exitCode, 0)
        XCTAssertEqual(detached.stragglersTerminated, 1)
        let holdingPipe = try await shell.run(.argv(["/bin/sh", "-c", "sleep 60 & echo $!"]))
        XCTAssertEqual(holdingPipe.exitCode, 0)
        XCTAssertEqual(holdingPipe.stragglersTerminated, 1)
        XCTAssertLessThan(holdingPipe.elapsedMs, 5000)
        for output in [detached.stdout, holdingPipe.stdout] {
            let pid = pid_t(output.trimmingCharacters(in: .whitespacesAndNewlines))!
            XCTAssertTrue(processIsGone(pid), "sleep \(pid) survived")
        }
    }

    func testCancellationEndsTheGroupAndThrows() async throws {
        let shell = self.shell
        let task = Task { try await shell.run(["/bin/sleep", "60"]) }
        try await Task.sleep(for: .milliseconds(300))
        let started = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertEqual((error as? HostError)?.code, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testProtectedWorkingDirectoryIsRefused() async throws {
        await assertHostError(.policyDenied) { try await self.shell.run(["/bin/pwd"], cwd: "~/Library/Keychains") }
        let directory = try makeTemporaryDirectory(self)
        let result = try await shell.run(["/bin/pwd"], cwd: directory.path)
        XCTAssertEqual(result.stdout.trimmingCharacters(in: .newlines), PathResolver.canonical(directory.path))
    }

    func testBackgroundProcessIsRecordedAndTerminated() async throws {
        let ledger = RecordingLedger()
        let directory = try makeTemporaryDirectory(self)
        let log = directory.appendingPathComponent("out.log").path
        let process = try shell.spawnBackground(.argv(["/bin/sh", "-c", "echo started; exec sleep 60"]), logFile: log, ledger: ledger)
        XCTAssertEqual(HostProcesses.shared.isRunning(process.pid), true)
        let entry = try XCTUnwrap(ledger.entries.first)
        XCTAssertEqual(entry.kind, .processSpawned)
        XCTAssertEqual(entry.undo, .terminateProcess(pid: process.pid))
        XCTAssertTrue(entry.cleanupByDefault)

        // The child may not have printed yet; wait (bounded) for its first line before ending it.
        let deadline = Date().addingTimeInterval(5)
        while (try? String(contentsOfFile: log, encoding: .utf8)) != "started\n" && Date() < deadline { usleep(20_000) }
        let ended = try await Shell.terminate(pid: process.pid, grace: .seconds(1))
        XCTAssertTrue(ended.wasRunning)
        XCTAssertEqual(ended.signal, SIGTERM)
        XCTAssertEqual(HostProcesses.shared.isRunning(process.pid), false)
        XCTAssertEqual(try String(contentsOfFile: log, encoding: .utf8), "started\n")
        let again = try await Shell.terminate(pid: process.pid)
        XCTAssertFalse(again.wasRunning, "ending it twice is harmless")
        await assertHostError(.notFound) { try await Shell.terminate(pid: getppid()) }
    }
}
