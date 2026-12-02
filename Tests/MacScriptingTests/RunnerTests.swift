import Carbon
import Foundation
import HostKit
import XCTest
@testable import MacScripting

/// The runner with scripts that send no Apple Events to other apps: no consent, no app touched.
final class RunnerTests: XCTestCase {
    let runner = AppleEventRunner()

    func testAppleScriptValues() async throws {
        let result = try await runner.run("return {1, 2.5, \"x\", true, {name:\"n\", |my key|:3}, missing value}")
        XCTAssertEqual(result.value, [1, 2.5, "x", true, ["name": "n", "my key": 3], nil])
        XCTAssertEqual(result.channel, ChannelUse(.scripting, "applescript"))
        XCTAssertGreaterThan(result.elapsedMs, 0)
    }

    func testJavaScriptValues() async throws {
        let result = try await runner.run("[1, 'a', {b: 2, c: [true, null]}]", language: .javaScript)
        XCTAssertEqual(result.value, [1, "a", ["b": 2, "c": [true, nil]]])
        XCTAssertEqual(result.channel.mechanism, "jxa")
    }

    func testHostileLiteralsThroughTheRunner() async throws {
        for text in HostileStrings.all.prefix(30) {
            let result = try await runner.run("return " + AppleScriptLiteral.string(text))
            XCTAssertEqual(result.value, .string(HostileStrings.asDescriptorText(text)))
        }
    }

    func testCompileErrorCarriesNumberAndRange() async {
        do {
            _ = try await runner.run("set x to 1\nreturn x +")
            XCTFail("expected a syntax error")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .scriptError)
            XCTAssertEqual(error.details?["phase"], "compile")
            XCTAssertNotNil(error.details?["number"]?.intValue)
            XCTAssertNotNil(error.details?["range"]?["location"]?.intValue)
            XCTAssertTrue(error.message.hasPrefix("Syntax error"), error.message)
        } catch { XCTFail("\(error)") }
    }

    func testRuntimeErrorCarriesNumberMessageAndRange() async {
        do {
            _ = try await runner.run("set a to 1\nerror \"boom\" number 42")
            XCTFail("expected an error")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .scriptError)
            XCTAssertEqual(error.message, "boom")
            XCTAssertEqual(error.details?["number"], 42)
            XCTAssertEqual(error.details?["phase"], "run")
            // AppleScript points at the error's argument: "boom" on the second line.
            XCTAssertEqual(error.details?["range"]?["location"], 17)
            XCTAssertEqual(error.details?["range"]?["length"], 6)
        } catch { XCTFail("\(error)") }
    }

    func testJavaScriptError() async {
        do {
            _ = try await runner.run("throw new Error('nope')", language: .javaScript)
            XCTFail("expected an error")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .scriptError)
            XCTAssertTrue(error.message.contains("nope"), error.message)
        } catch { XCTFail("\(error)") }
    }

    func testAppleScriptLoopStopsAtTheDeadline() async {
        let start = Date()
        do {
            _ = try await runner.run("set x to 0\nrepeat\nset x to x + 1\nend repeat", timeout: 0.5)
            XCTFail("expected a timeout")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .timeout)
        } catch { XCTFail("\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    func testCancellationStopsTheRun() async {
        let task = Task { try await self.runner.run("set x to 0\nrepeat\nset x to x + 1\nend repeat", timeout: 20) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let start = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .cancelled)
        } catch { XCTFail("\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testJavaScriptLoopIsAbandonedAtTheDeadline() async throws {
        // JXA never checks in while JavaScript runs; the caller still gets an answer at the deadline.
        let start = Date()
        do {
            _ = try await runner.run("var end = Date.now() + 1500; while (Date.now() < end) {}; 'done'", language: .javaScript, timeout: 0.3)
            XCTFail("expected a timeout")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .timeout)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.2)
        XCTAssertEqual(ScriptWorker.stuckCount, 1)
        for _ in 0..<40 where ScriptWorker.stuckCount > 0 { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(ScriptWorker.stuckCount, 0, "the abandoned thread finishes on its own")
    }

    func testShellIsRefusedUnlessAllowed() async throws {
        do {
            _ = try await runner.run("do shell script \"echo hi\"")
            XCTFail("expected a refusal")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .policyDenied)
            XCTAssertEqual(error.details?["event"], "sysoexec")
        }
        // Also proves scripting additions work on the worker thread after the main-thread warm-up.
        let allowed = try await runner.run("do shell script \"echo hi\"", policy: ScriptPolicy(allowShell: true))
        XCTAssertEqual(allowed.value, "hi")
        let date = try await runner.run("return (current date) is not missing value")
        XCTAssertEqual(date.value, true)
    }

    func testArgumentsAreChecked() async {
        for timeout in [0.0, -1, 601] {
            do { _ = try await runner.run("return 1", timeout: timeout); XCTFail("timeout \(timeout)") } catch let error as HostError {
                XCTAssertEqual(error.code, .invalidArguments)
            } catch { XCTFail("\(error)") }
        }
        do {
            _ = try await runner.run("return 1", target: .bundleID("com.thirdhand.tests.not-installed"))
            XCTFail("expected app_not_running")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .appNotRunning)
        } catch { XCTFail("\(error)") }
    }
}

/// The send proc's rules, exercised with events addressed to this process and a stub in place of OSA's
/// own send proc, so nothing is ever delivered.
final class SendProcTests: XCTestCase {
    static let forwarded = ForwardLog()

    static let stub: OSASendUPP = { event, _, _, _, timeout, _, _, _ in
        SendProcTests.forwarded.add(ScriptSession.targetPID(event!), timeout)
        return OSErr(noErr)
    }

    override func setUp() { Self.forwarded.clear() }

    func session(_ policy: ScriptPolicy = ScriptPolicy(), timeout: TimeInterval = 5, pinnedPID: pid_t? = nil, bundle: String? = nil) -> ScriptSession {
        let session = ScriptSession(policy: policy, timeout: timeout, pinnedPID: pinnedPID, pinnedBundleID: bundle)
        session.defaultSend = Self.stub
        return session
    }

    func send(_ session: ScriptSession, _ eventCode: String, to target: NSAppleEventDescriptor, timeout: Int32 = -1) -> OSErr {
        let codes = FourCC.eventCode(eventCode)!
        let event = NSAppleEventDescriptor.appleEvent(withEventClass: codes.eventClass.rawValue, eventID: codes.eventID.rawValue,
                                                      targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                                      transactionID: AETransactionID(kAnyTransactionID))
        return session.send(event.aeDesc!, nil, AESendMode(kAEWaitReply), AESendPriority(kAENormalPriority), timeout, nil, nil)
    }

    var me: NSAppleEventDescriptor { NSAppleEventDescriptor(processIdentifier: getpid()) }

    func testShellAndDialogsToSelfAreRefused() {
        let session = session()
        XCTAssertEqual(send(session, "sysoexec", to: me), OSErr(errAEEventNotPermitted))
        XCTAssertEqual(session.refused?.code, .policyDenied)
        XCTAssertEqual(send(self.session(), "sysodlog", to: me), OSErr(errAEEventNotPermitted))
        XCTAssertEqual(send(self.session(), "gtqpchlt", to: me), OSErr(errAEEventNotPermitted))
        XCTAssertTrue(Self.forwarded.calls.isEmpty, "refused events are never handed on")
        XCTAssertEqual(send(self.session(ScriptPolicy(allowShell: true, allowUserInteraction: true)), "sysodlog", to: me), OSErr(noErr))
        XCTAssertEqual(send(self.session(), "misccurd", to: me), OSErr(noErr), "harmless additions pass")
        XCTAssertEqual(Self.forwarded.calls.count, 2)
    }

    func testStoppedSessionsSendNothing() {
        let cancelled = session()
        cancelled.stop(.cancelled)
        XCTAssertEqual(send(cancelled, "misccurd", to: me), OSErr(userCanceledErr))
        let timedOut = session()
        timedOut.stop(.timedOut)
        XCTAssertEqual(send(timedOut, "misccurd", to: me), OSErr(errAETimeout))
        XCTAssertTrue(Self.forwarded.calls.isEmpty)
    }

    func testEventTimeoutsAreCutToTheDeadline() {
        let session = session(timeout: 2)
        _ = send(session, "misccurd", to: me, timeout: -1)
        _ = send(session, "misccurd", to: me, timeout: 30)
        _ = send(session, "misccurd", to: me, timeout: 100_000)
        let ticks = Self.forwarded.calls.map(\.ticks)
        XCTAssertEqual(ticks.count, 3)
        XCTAssertTrue((100...120).contains(ticks[0]), "default timeout becomes the time left: \(ticks[0])")
        XCTAssertEqual(ticks[1], 30)
        XCTAssertLessThanOrEqual(ticks[2], 120)
    }

    func testPinnedSessionsReaddressEventsForThePinnedApp() {
        // An event for a bundle id goes to the pinned process instead.
        let bundle = "com.thirdhand.tests.pinned"
        let session = session(pinnedPID: getpid(), bundle: bundle)
        XCTAssertEqual(send(session, "coregetd", to: NSAppleEventDescriptor(bundleIdentifier: bundle)), OSErr(noErr))
        XCTAssertEqual(Self.forwarded.calls.first?.pid, getpid())
    }

    func testAppsThatAreNotRunningAreRefused() {
        let session = session()
        XCTAssertEqual(send(session, "coregetd", to: NSAppleEventDescriptor(bundleIdentifier: "com.thirdhand.tests.absent")), OSErr(procNotFound))
        XCTAssertEqual(session.refused?.code, .appNotRunning)
        XCTAssertTrue(Self.forwarded.calls.isEmpty)
    }

    func testConsentStatusCodes() {
        XCTAssertEqual(AutomationConsent.status(osStatus: noErr), .granted)
        XCTAssertEqual(AutomationConsent.status(osStatus: OSStatus(errAEEventNotPermitted)), .denied)
        XCTAssertEqual(AutomationConsent.status(osStatus: OSStatus(errAEEventWouldRequireUserConsent)), .wouldPrompt)
        XCTAssertEqual(AutomationConsent.status(osStatus: OSStatus(procNotFound)), .notRunning)
        XCTAssertEqual(AutomationConsent.error(for: .wouldPrompt, target: "X")?.code, .consentRequired)
        XCTAssertNil(AutomationConsent.error(for: .wouldPrompt, target: "X", allowPrompt: true))
        XCTAssertEqual(AutomationConsent.error(for: .denied, target: "X", allowPrompt: true)?.code, .consentRequired)
        XCTAssertEqual(AutomationConsent.error(for: .notRunning, target: "X")?.code, .appNotRunning)
        XCTAssertEqual(AutomationConsent.status(for: .bundleID("com.thirdhand.tests.absent")), .notRunning)
    }
}

final class ForwardLog: @unchecked Sendable {
    struct Call { let pid: pid_t?; let ticks: Int32 }
    private let lock = NSLock()
    private var log: [Call] = []
    var calls: [Call] { lock.withLock { log } }
    func add(_ pid: pid_t?, _ ticks: Int32) { lock.withLock { log.append(Call(pid: pid, ticks: ticks)) } }
    func clear() { lock.withLock { log.removeAll() } }
}
