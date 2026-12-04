import Foundation
import HostEngine
import HostKit
import OSLog
import XCTest
@testable import HenchLink
import HenchBrowser
import HenchSDK
import AppKit

// MARK: Stand-ins

/// The browser, as signing in sees it: a page with a sign-in form (or none), which a fill changes to the next of `after`
/// (or makes fail). It is the one place the values may reach, so it keeps the fills it was given.
private final class FakeBrowser: SignInFilling, @unchecked Sendable {
    typealias Form = (host: String, username: Bool, password: Bool, code: Bool)

    private let lock = NSLock()
    private var page: Form?
    private var pages: [Form?]
    private var given: [SignInValues] = []
    private var failing = false

    /// `page`: the form now; `after`: the page after each fill, in turn (the last one stays).
    init(page: Form?, after: [Form?] = [nil]) {
        self.page = page
        pages = after
    }

    var fills: [SignInValues] { lock.withLock { given } }
    var failsToFill: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    func signInFields() async -> Form? { lock.withLock { page } }

    func fillSignIn(username: String?, password: String?, code: String?) async throws -> (host: String, title: String) {
        try lock.withLock {
            given.append(SignInValues(username: username, password: password, code: code))
            if failing { throw FakeBrowserError.couldNotFill }
            let host = page?.host ?? "example.com"
            if !pages.isEmpty { page = pages.count > 1 ? pages.removeFirst() : pages[0] }
            return (host, "After")
        }
    }
}

private enum FakeBrowserError: Error {
    case couldNotFill
}

private struct TimedOut: Error {
    var what: String
}

private let githubForm: FakeBrowser.Form = ("www.GitHub.com", true, true, false)
private let codeForm: FakeBrowser.Form = ("github.com", false, false, true)

/// What the relay showed, in order.
private final class Shown: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [SignInRequest] = []
    private var accepting = true

    var accepts: Bool {
        get { lock.withLock { accepting } }
        set { lock.withLock { accepting = newValue } }
    }

    func add(_ request: SignInRequest) -> Bool {
        lock.withLock {
            requests.append(request)
            return accepting
        }
    }

    var all: [SignInRequest] { lock.withLock { requests } }
    var statuses: [SignInStatus] { all.map(\.status) }

    func first(within seconds: Double = 5, file: StaticString = #filePath, line: UInt = #line,
               where matches: (SignInRequest) -> Bool) async throws -> SignInRequest {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let found = all.first(where: matches) { return found }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("nothing matching was shown: \(statuses)", file: file, line: line)
        throw TimedOut(what: "a request")
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date()
    var now: Date {
        get { lock.withLock { date } }
        set { lock.withLock { date = newValue } }
    }
}

private func code(_ error: Error) -> String {
    if let error = error as? LinkError { return error.code }
    return HostError.from(error).code.rawValue
}

/// Asserts the call throws with this code.
private func assertThrows(_ expected: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line,
                          _ body: () async throws -> Void) async {
    do {
        try await body()
        XCTFail("expected \(expected): \(message)", file: file, line: line)
    } catch {
        XCTAssertEqual(code(error), expected, "\(message) \(error)", file: file, line: line)
    }
}

// MARK: The relay

/// Signing in from the iPhone, on the Mac: what is asked, how an answer must match, trying again, the next step, expiry,
/// cancelling and stopping.
final class SignInRelayTests: XCTestCase {
    private func relay(_ browser: FakeBrowser, shown: Shown, lifetime: TimeInterval = 60, tries: Int = 3) async -> SignInRelay {
        let relay = SignInRelay(filling: browser, lifetime: lifetime, settle: 0, tries: tries)
        await relay.present { shown.add($0) }
        return relay
    }

    /// Starts a request, and returns it with the request as first shown.
    private func ask(_ relay: SignInRelay, _ shown: Shown, reason: String = "To check your notifications")
        async throws -> (Task<SignInResult, Error>, SignInRequest) {
        let count = shown.all.count
        let asking = Task { try await relay.request(reason: reason) }
        _ = try await shown.first { _ in shown.all.count > count }
        return (asking, shown.all[count])
    }

    func testItAsksForTheFormsFieldsFillsWhatTheySendAndSaysOnlyWhetherItWorked() async throws {
        let browser = FakeBrowser(page: githubForm)
        let shown = Shown()
        let relay = await relay(browser, shown: shown)
        let (asking, request) = try await ask(relay, shown, reason: "To check your\nnotifications")
        XCTAssertEqual(request.site, "github.com", "the host as people say it")
        XCTAssertEqual(request.title, "Sign in to github.com")
        XCTAssertEqual(request.reason, "To check your notifications")
        XCTAssertEqual(request.fields, [.username, .password])
        XCTAssertEqual(request.status, .pending)
        XCTAssertEqual(request.attempt, 1)
        let waiting = await relay.waiting
        XCTAssertEqual(waiting?.id, request.id)

        try await relay.answer(request.id, attempt: 1, values: SignInValues(username: " sam@example.com ", password: " pa ss ", code: "999"))
        let result = try await asking.value
        XCTAssertEqual(result, SignInResult(signedIn: true, site: "github.com", message: "Signed in to github.com."))
        XCTAssertEqual(result.structured, ["signed_in": true, "site": "github.com", "message": "Signed in to github.com."])
        XCTAssertEqual(browser.fills.count, 1)
        XCTAssertEqual(browser.fills[0].username, "sam@example.com")
        XCTAssertEqual(browser.fills[0].password, " pa ss ", "a password is typed as it was sent")
        XCTAssertNil(browser.fills[0].code, "only the fields the form has")
        XCTAssertEqual(shown.statuses, [.pending, .signingIn, .signedIn])
        let after = await relay.waiting
        XCTAssertNil(after)
        XCTAssertEqual("\(browser.fills[0])", "SignInValues(redacted)", "values never print")
        XCTAssertFalse(String(reflecting: browser.fills[0]).contains("sam@"))
        var dumped = ""
        dump(browser.fills[0], to: &dumped)
        XCTAssertFalse(dumped.contains("sam@") || dumped.contains("pa ss"), dumped)
    }

    func testOnlyAnAnswerToTheRequestAndItsAttemptIsTakenOnce() async throws {
        let browser = FakeBrowser(page: githubForm)
        let shown = Shown()
        let relay = await relay(browser, shown: shown)
        let (asking, request) = try await ask(relay, shown)
        let values = SignInValues(username: "sam", password: "secret")

        await assertThrows("not_found") { try await relay.answer("some-other-id", attempt: 1, values: values) }
        await assertThrows("not_found") { try await relay.answer(request.id, attempt: 2, values: values) }
        await assertThrows("invalid_request", "a field the form has is missing") {
            try await relay.answer(request.id, attempt: 1, values: SignInValues(username: "sam"))
        }
        await assertThrows("invalid_request", "too long") {
            try await relay.answer(request.id, attempt: 1, values: SignInValues(username: "sam", password: String(repeating: "x", count: 1025)))
        }
        XCTAssertTrue(browser.fills.isEmpty)
        try await relay.answer(request.id, attempt: 1, values: values)
        await assertThrows("not_found", "the same answer again") { try await relay.answer(request.id, attempt: 1, values: values) }
        _ = try await asking.value
        await assertThrows("not_found", "a late answer") { try await relay.answer(request.id, attempt: 2, values: values) }
        XCTAssertEqual(browser.fills.count, 1)
    }

    func testATryThatDidntWorkCanBeTriedAgainUntilTheTriesRunOut() async throws {
        // The same form comes back: the password was wrong.
        let browser = FakeBrowser(page: githubForm, after: [githubForm, nil])
        let shown = Shown()
        let relay = await relay(browser, shown: shown)
        let (asking, request) = try await ask(relay, shown)
        try await relay.answer(request.id, attempt: 1, values: SignInValues(username: "sam", password: "wrong"))
        let again = try await shown.first { $0.status == .pending && $0.attempt == 2 }
        XCTAssertEqual(again.note, "Didn't work, try again")
        XCTAssertEqual(again.id, request.id, "the same card, asking again")
        await assertThrows("not_found", "the first answer can't be sent again") {
            try await relay.answer(request.id, attempt: 1, values: SignInValues(username: "sam", password: "wrong"))
        }
        try await relay.answer(request.id, attempt: 2, values: SignInValues(username: "sam", password: "right"))
        let result = try await asking.value
        XCTAssertTrue(result.signedIn)
        XCTAssertEqual(browser.fills.map(\.password), ["wrong", "right"])

        let stubborn = FakeBrowser(page: githubForm, after: [githubForm])
        let seen = Shown()
        let strict = await self.relay(stubborn, shown: seen, tries: 2)
        let (trying, asked) = try await ask(strict, seen)
        try await strict.answer(asked.id, attempt: 1, values: SignInValues(username: "sam", password: "a"))
        _ = try await seen.first { $0.status == .pending && $0.attempt == 2 }
        try await strict.answer(asked.id, attempt: 2, values: SignInValues(username: "sam", password: "b"))
        let failed = try await trying.value
        XCTAssertFalse(failed.signedIn)
        XCTAssertTrue(failed.message.contains("didn't work after 2 tries"), failed.message)
        XCTAssertEqual(seen.statuses.last, .failed)
        XCTAssertEqual(seen.all.last?.note, "Didn't work")
    }

    func testAFillThatFailsIsATryThatDidntWork() async throws {
        let browser = FakeBrowser(page: githubForm)
        browser.failsToFill = true
        let shown = Shown()
        let relay = await relay(browser, shown: shown)
        let (asking, request) = try await ask(relay, shown)
        try await relay.answer(request.id, attempt: 1, values: SignInValues(username: "sam", password: "pw"))
        let again = try await shown.first { $0.status == .pending && $0.attempt == 2 }
        XCTAssertEqual(again.note, "Didn't work, try again")
        try await relay.cancel(request.id)
        let result = try await asking.value
        XCTAssertFalse(result.signedIn)
        XCTAssertFalse(result.message.contains("couldNotFill"), "the browser's error is not passed on")
    }

    func testACodeNextIsAskedForWithItsOwnRequest() async throws {
        let browser = FakeBrowser(page: githubForm, after: [codeForm, nil])
        let shown = Shown()
        let relay = await relay(browser, shown: shown)
        let (asking, request) = try await ask(relay, shown)
        try await relay.answer(request.id, attempt: 1, values: SignInValues(username: "sam", password: "pw"))
        let first = try await asking.value
        XCTAssertFalse(first.signedIn)
        XCTAssertEqual(first.message, "Sent. github.com now asks for a one-time code: call request_sign_in again so they can enter it on their iPhone.")
        XCTAssertEqual(shown.statuses.last, .sent)

        let (again, code) = try await ask(relay, shown, reason: "GitHub wants a code")
        XCTAssertEqual(code.fields, [.code])
        XCTAssertEqual(code.title, "Enter the code for github.com")
        XCTAssertNotEqual(code.id, request.id)
        try await relay.answer(code.id, attempt: 1, values: SignInValues(username: "ignored", code: "123 456"))
        let second = try await again.value
        XCTAssertTrue(second.signedIn)
        XCTAssertEqual(browser.fills.last?.code, "123456")
        XCTAssertNil(browser.fills.last?.username, "a code step fills only the code")
    }

    func testItExpiresAndALateAnswerIsRefused() async throws {
        let browser = FakeBrowser(page: githubForm)
        let shown = Shown()
        let relay = await relay(browser, shown: shown, lifetime: 0.3)
        let (asking, request) = try await ask(relay, shown)
        let result = try await asking.value
        XCTAssertFalse(result.signedIn)
        XCTAssertEqual(result.message, "They didn't sign in to github.com in time; the request expired.")
        XCTAssertEqual(shown.statuses, [.pending, .expired])
        XCTAssertLessThanOrEqual(request.expiresAt, Int64(Date().timeIntervalSince1970 * 1000))
        await assertThrows("not_found") { try await relay.answer(request.id, attempt: 1, values: SignInValues(username: "a", password: "b")) }
        XCTAssertTrue(browser.fills.isEmpty)
    }

    func testAnAnswerAfterTheExpiryButBeforeTheTimerIsRefused() async throws {
        let clock = Clock()
        let browser = FakeBrowser(page: githubForm)
        let shown = Shown()
        let relay = SignInRelay(filling: browser, lifetime: 60, settle: 0, now: { clock.now })
        await relay.present { shown.add($0) }
        let (asking, request) = try await ask(relay, shown)
        clock.now = clock.now.addingTimeInterval(61)
        await assertThrows("not_found") { try await relay.answer(request.id, attempt: 1, values: SignInValues(username: "a", password: "b")) }
        let result = try await asking.value
        XCTAssertEqual(result.message, "They didn't sign in to github.com in time; the request expired.")
        XCTAssertTrue(browser.fills.isEmpty)
    }

    func testTheyCanCancelAndStopEndsIt() async throws {
        let browser = FakeBrowser(page: githubForm)
        let shown = Shown()
        let relay = await relay(browser, shown: shown)
        let (asking, request) = try await ask(relay, shown)
        await assertThrows("invalid_arguments", "one at a time") { _ = try await relay.request(reason: "again") }
        try await relay.cancel(request.id)
        let cancelled = try await asking.value
        XCTAssertEqual(cancelled.message, "They didn't sign in to github.com: they cancelled.")
        await assertThrows("not_found") { try await relay.cancel(request.id) }

        let (stopping, _) = try await ask(relay, shown)
        await relay.stopAll()
        let stopped = try await stopping.value
        XCTAssertEqual(stopped.message, "They didn't sign in to github.com: it was stopped.")
        XCTAssertEqual(shown.statuses.suffix(2), [.pending, .cancelled])

        // A planner that gives up waiting (its call is cancelled) stops it too.
        let (givingUp, _) = try await ask(relay, shown)
        givingUp.cancel()
        let gaveUp = try await givingUp.value
        XCTAssertFalse(gaveUp.signedIn)
        let waiting = await relay.waiting
        XCTAssertNil(waiting)
        XCTAssertTrue(browser.fills.isEmpty)
    }

    func testNoFormPasskeysAndNoConversationAreSaid() async throws {
        let shown = Shown()
        let none = await relay(FakeBrowser(page: nil), shown: shown)
        do {
            _ = try await none.request(reason: "x")
            XCTFail("there's no form")
        } catch {
            XCTAssertEqual(code(error), "not_found")
            XCTAssertTrue("\(error)".contains("passkey"), "\(error)")
        }
        let passkeyOnly = await relay(FakeBrowser(page: ("github.com", false, false, false)), shown: shown)
        await assertThrows("not_found") { _ = try await passkeyOnly.request(reason: "x") }
        XCTAssertTrue(shown.all.isEmpty, "nothing is asked")

        shown.accepts = false
        let nobody = await relay(FakeBrowser(page: githubForm), shown: shown)
        await assertThrows("unavailable", "no conversation to show it in") { _ = try await nobody.request(reason: "x") }
        let left = await nobody.waiting
        XCTAssertNil(left)

        await assertThrows("unavailable", "no browser") { _ = try await SignInRelay(filling: nil).request(reason: "x") }
    }

    func testTheToolIsOfferedOnlyWithABrowser() throws {
        let without = OperationRegistry()
        SignInOperation.register(without, relay: SignInRelay(filling: nil))
        XCTAssertNil(without.operation(named: "request_sign_in"), "no browser, no tool")

        let with = OperationRegistry()
        SignInOperation.register(with, relay: SignInRelay(filling: FakeBrowser(page: nil)))
        let spec = try XCTUnwrap(with.operation(named: "request_sign_in")?.spec)
        XCTAssertEqual(spec.inputSchema["required"], ["reason"])
        XCTAssertEqual(spec.inputSchema["properties"]?.objectValue?.keys.sorted(), ["reason"], "it takes no value of theirs")
        XCTAssertTrue(spec.description.contains("passkey"))
        XCTAssertTrue(PlannerConfiguration.allowedTools.contains("request_sign_in"))

        let home = HenchHome(root: URL(fileURLWithPath: "/tmp/hench-home"))
        let plain = HenchInstructions.make(userName: "Sam", macName: "Studio", home: home)
        let signing = HenchInstructions.make(userName: "Sam", macName: "Studio", home: home, signIn: true)
        XCTAssertFalse(plain.contains("request_sign_in"))
        XCTAssertTrue(signing.contains("request_sign_in"))
        XCTAssertTrue(signing.contains("never ask for a password in the chat"))
        XCTAssertTrue(signing.contains("passkey"))
    }
}

// MARK: Through the link

/// A phone paired over TLS, as in the coordinator's tests: requests, and the pushes that come between.
private final class TestPhone {
    let client: PinnedClient
    private(set) var pushes: [[String: Any]] = []

    init(_ link: LinkCoordinator) async throws {
        for _ in 0..<200 where link.server.port == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        let port = try XCTUnwrap(link.server.port, "the link could not listen")
        client = PinnedClient(port: port, fingerprint: link.server.identity.fingerprint)
        let paired = try await request(["type": "pair", "protocol": 1, "code": link.pairing.newCode().code,
                                        "device": ["id": "phone-1", "name": "Test iPhone"]])
        XCTAssertEqual(paired["ok"] as? Bool, true, "\(paired)")
    }

    func request(_ message: [String: Any]) async throws -> [String: Any] {
        let id = UUID().uuidString
        var message = message
        message["id"] = id
        try await client.send(message)
        while true {
            let received = try await client.receive()
            if received["type"] as? String == "result", received["id"] as? String == id { return received }
            pushes.append(received)
        }
    }

    /// The first event pushed that matches, reading more pushes for up to `seconds`.
    func event(within seconds: Double = 10, file: StaticString = #filePath, line: UInt = #line,
               where matches: @escaping ([String: Any]) -> Bool) async throws -> [String: Any] {
        let found = { (message: [String: Any]) -> [String: Any]? in
            guard message["type"] as? String == "event", let event = message["event"] as? [String: Any], matches(event) else { return nil }
            return event
        }
        if let event = pushes.lazy.compactMap(found).first { return event }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let received = try await withThrowingTaskGroup(of: [String: Any]?.self) { group in
                group.addTask { try await self.client.receive() }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard let received else { break }
            pushes.append(received)
            if let event = found(received) { return event }
        }
        XCTFail("no matching event within \(seconds) s", file: file, line: line)
        throw TimedOut(what: "an event")
    }

    /// Everything the phone was sent, as text.
    var received: String {
        pushes.compactMap { try? JSONSerialization.data(withJSONObject: $0) }.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
    }

    func close() { client.close() }
}

private func kind(_ kind: String, _ status: String? = nil) -> ([String: Any]) -> Bool {
    { event in event["kind"] as? String == kind && (status == nil || event["status"] as? String == status) }
}

private func step(titled title: String) -> ([String: Any]) -> Bool {
    { event in event["kind"] as? String == "step" && event["title"] as? String == title }
}

/// The card on the phone and the step on the Mac, over the real link: the planner's call waits while the phone answers.
final class SignInLinkTests: XCTestCase {
    private var root: URL!
    private var host: ActionHost!
    private var harness: ScriptedHarness!
    private var browser: FakeBrowser!
    private var relay: SignInRelay!
    private var registry: OperationRegistry!
    private var link: LinkCoordinator!
    private var phone: TestPhone!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-signin-\(UUID().uuidString)")
        host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                         persistTasks: false))
        harness = ScriptedHarness()
        browser = FakeBrowser(page: githubForm)
        relay = SignInRelay(filling: browser, settle: 0)
        registry = OperationRegistry()
        SignInOperation.register(registry, relay: relay)
        link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                               version: "test", harness: harness, home: HenchHome(root: root.appendingPathComponent("home")), signIns: relay)
        await link.start()
        phone = try await TestPhone(link)
    }

    override func tearDown() async throws {
        phone?.close()
        await link?.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// The planner calls request_sign_in, as Claude would through Hench SDK.
    private func call(reason: String = "To check your GitHub notifications") -> Task<JSONValue, Error> {
        let operation = registry.operation(named: "request_sign_in")!
        let context = OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                                       policy: PolicyEngine(config: HostConfig()) { _ in nil })
        return Task { try await operation.handler(Arguments(["reason": .string(reason)]), context).structured }
    }

    /// Starts a turn that has called request_sign_in and waits.
    private func startTurn() async throws -> String {
        harness.then(.init(updates: [.toolStarted(id: "c1", name: "mcp__hench__request_sign_in", input: ["reason": "To check your GitHub notifications"])],
                           waits: true))
        let sent = try await phone.request(["type": "message.send", "text": "Any GitHub notifications?"])
        let taskID = try XCTUnwrap((sent["data"] as? [String: Any])?["task_id"] as? String, "\(sent)")
        _ = try await phone.event(where: step(titled: "Waiting for you to sign in on your iPhone"))
        return taskID
    }

    func testTheCardAsksThePhoneTheStepNamesTheSiteAndThePlannerHearsOnlyTheOutcome() async throws {
        let taskID = try await startTurn()
        let asking = call()
        let card = try await phone.event(where: kind("sign_in", "pending"))
        XCTAssertEqual(card["task_id"] as? String, taskID)
        XCTAssertEqual(card["title"] as? String, "Sign in to github.com")
        XCTAssertEqual(card["detail"] as? String, "To check your GitHub notifications")
        XCTAssertEqual(card["site"] as? String, "github.com")
        XCTAssertEqual(card["fields"] as? [String], ["username", "password"])
        XCTAssertEqual(card["attempt"] as? Int, 1)
        let expires = try XCTUnwrap((card["expires_at"] as? NSNumber)?.doubleValue)
        XCTAssertEqual(expires / 1000, Date().addingTimeInterval(300).timeIntervalSince1970, accuracy: 10, "about five minutes")
        let id = try XCTUnwrap(card["sign_in_id"] as? String)
        _ = try await phone.event(where: step(titled: "Waiting for you to sign in to github.com on your iPhone"))

        let wrong = try await phone.request(["type": "sign_in.respond", "sign_in_id": "nope", "attempt": 1, "username": "u", "password": "p"])
        XCTAssertEqual((wrong["error"] as? [String: Any])?["code"] as? String, "not_found")
        let answered = try await phone.request(["type": "sign_in.respond", "sign_in_id": id, "attempt": 1,
                                                "username": "sam@example.com", "password": "correct horse"])
        XCTAssertEqual(answered["ok"] as? Bool, true, "\(answered)")
        XCTAssertEqual((answered["data"] as? [String: Any])?.isEmpty, true, "the answer says nothing back")
        let result = try await asking.value
        XCTAssertEqual(result, ["signed_in": true, "site": "github.com", "message": "Signed in to github.com."])
        _ = try await phone.event(where: kind("sign_in", "signed_in"))
        _ = try await phone.event(where: step(titled: "Signed in to github.com"))
        XCTAssertEqual(browser.fills.first?.password, "correct horse")

        let replay = try await phone.request(["type": "sign_in.respond", "sign_in_id": id, "attempt": 1,
                                              "username": "sam@example.com", "password": "correct horse"])
        XCTAssertEqual((replay["error"] as? [String: Any])?["code"] as? String, "not_found", "a replay is refused")
        XCTAssertEqual(browser.fills.count, 1)
        harness.current?.release()
    }

    func testStopEndsTheCardAndTheCall() async throws {
        let taskID = try await startTurn()
        let asking = call()
        _ = try await phone.event(where: kind("sign_in", "pending"))
        let stopped = try await phone.request(["type": "task.stop", "task_id": taskID])
        XCTAssertEqual(stopped["ok"] as? Bool, true)
        let result = try await asking.value
        XCTAssertEqual(result["signed_in"], false)
        XCTAssertEqual(result["message"], "They didn't sign in to github.com: it was stopped.")
        _ = try await phone.event(where: kind("sign_in", "cancelled"))
        XCTAssertTrue(browser.fills.isEmpty)
    }

    func testCancelOnThePhoneAndNoCardWithoutAConversation() async throws {
        // Nothing of the person's runs: nothing is asked.
        do {
            _ = try await call().value
            XCTFail("no conversation to ask in")
        } catch {
            XCTAssertEqual(code(error), "unavailable")
        }
        _ = try await startTurn()
        let asking = call()
        let card = try await phone.event(where: kind("sign_in", "pending"))
        let id = try XCTUnwrap(card["sign_in_id"] as? String)
        let cancelled = try await phone.request(["type": "sign_in.cancel", "sign_in_id": id])
        XCTAssertEqual(cancelled["ok"] as? Bool, true)
        let result = try await asking.value
        XCTAssertEqual(result["message"], "They didn't sign in to github.com: they cancelled.")
        _ = try await phone.event(where: kind("sign_in", "cancelled"))
        _ = try await phone.event(where: step(titled: "Didn’t sign in to github.com"))
        harness.current?.release()
    }

    func testWithoutABrowserTheLinkRefusesAnswers() async throws {
        let plain = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("plain"),
                                    version: "test", harness: ScriptedHarness(), home: HenchHome(root: root.appendingPathComponent("plain-home")),
                                    signIns: SignInRelay(filling: nil))
        XCTAssertNil(plain.signIns, "a relay with nothing to fill is no relay")
        await plain.start()
        let other = try await TestPhone(plain)
        let refused = try await other.request(["type": "sign_in.respond", "sign_in_id": "x", "attempt": 1, "username": "u", "password": "p"])
        XCTAssertEqual((refused["error"] as? [String: Any])?["code"] as? String, "not_found")
        other.close()
        await plain.stop()
    }
}

// MARK: Through iCloud

/// The answer through iCloud: a `Command` deleted as soon as it is read, refused when old.
final class SignInCloudTests: XCTestCase {
    private var root: URL!
    private var host: ActionHost!
    private var harness: ScriptedHarness!
    private var browser: FakeBrowser!
    private var relay: SignInRelay!
    private var link: LinkCoordinator!
    private var store: MemoryCloudStore!
    private var sync: CloudSync!
    private var suite: String!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-signin-cloud-\(UUID().uuidString)")
        host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                         persistTasks: false))
        harness = ScriptedHarness()
        browser = FakeBrowser(page: githubForm)
        relay = SignInRelay(filling: browser, settle: 0)
        link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                               version: "test", harness: harness, home: HenchHome(root: root.appendingPathComponent("home")), signIns: relay)
        await link.start()
        for _ in 0..<200 where link.server.port == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        store = MemoryCloudStore()
        suite = "hench-signin-tests-\(UUID().uuidString)"
        sync = makeSync()
        await sync.start()
    }

    override func tearDown() async throws {
        await sync?.stop()
        await link?.stop()
        UserDefaults().removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeSync() -> CloudSync {
        CloudSync(coordinator: link, store: store, directory: root.appendingPathComponent("cloud"), defaults: UserDefaults(suiteName: suite)!,
                  timing: .init(window: 0.05, fetchEvery: 3600, renewEvery: 3600))
    }

    private var mac: String { link.server.macID }

    private func command(_ body: JSONValue, at: Date = Date()) -> CloudRecord {
        CloudRecord(type: "Command", name: "command.\(mac).\(UUID().uuidString.lowercased())",
                    plain: ["mac": .string(mac), "device": .string("phone-1"), "at": .date(at)], encrypted: ["json": body.jsonString()])
    }

    private func replyName(_ command: CloudRecord) -> String {
        "reply.\(mac).\(command.name.dropFirst("command.\(mac).".count))"
    }

    private func reply(_ command: CloudRecord) async -> JSONValue? {
        await store.records[replyName(command)].flatMap { try? JSONValue.parse($0.encrypted["json"] ?? "") }
    }

    private func eventually(_ what: String, within seconds: Double = 5, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out waiting for \(what)")
        throw TimedOut(what: what)
    }

    /// The card, as the phone finds it in iCloud.
    private func card(_ status: String) async -> JSONValue? {
        await store.records(ofType: "Event").compactMap { try? JSONValue.parse($0.encrypted["json"] ?? "") }
            .first { $0["kind"]?.stringValue == "sign_in" && $0["status"]?.stringValue == status }
    }

    func testTheAnswerLeavesICloudBeforeItIsUsedAndALateOneIsRefused() async throws {
        harness.then(.init(updates: [], waits: true))
        let started = command(["type": "message.send", "id": "m1", "text": "Any GitHub notifications?"])
        await store.phoneSaves([started])
        try await eventually("the task") { await reply(started) != nil }

        let asking = Task { try await relay.request(reason: "To check your GitHub notifications") }
        try await eventually("the card in iCloud") { await card("pending") != nil }
        let pending = await card("pending")
        let id = try XCTUnwrap(pending?["sign_in_id"]?.stringValue)
        let alert = await store.records(ofType: "Alert").first { $0.encrypted["title"] == "Sign in to github.com" }
        XCTAssertEqual(alert?.encrypted["body"], "To check your GitHub notifications", "a notification says where, and why")

        // Too old: deleted, refused, never filled.
        let late = command(["type": "sign_in.respond", "id": "late", "sign_in_id": .string(id), "attempt": 1,
                            "username": "sam@example.com", "password": "correct horse"], at: Date().addingTimeInterval(-180))
        await store.phoneSaves([late])
        try await eventually("the late reply") { await reply(late) != nil }
        let refused = await reply(late)
        XCTAssertEqual(refused?["error"]?["code"]?.stringValue, "not_found")
        let lateLeft = await store.records[late.name]
        XCTAssertNil(lateLeft)
        XCTAssertTrue(browser.fills.isEmpty)

        let answer = command(["type": "sign_in.respond", "id": "a1", "sign_in_id": .string(id), "attempt": 1,
                              "username": "sam@example.com", "password": "correct horse"])
        await store.phoneSaves([answer])
        try await eventually("the reply") { await reply(answer) != nil }
        let answered = await reply(answer)
        XCTAssertEqual(answered?["ok"]?.boolValue, true, "\(String(describing: answered))")
        XCTAssertEqual(answered?["data"], [:])
        let result = try await asking.value
        XCTAssertTrue(result.signedIn)
        XCTAssertEqual(browser.fills.first?.password, "correct horse")

        let log = await store.log
        let deleted = log.firstIndex(of: .delete(answer.name))
        let replied = log.firstIndex { if case .save(let record) = $0 { return record.name == replyName(answer) }; return false }
        XCTAssertNotNil(deleted, "the answer is deleted from iCloud")
        XCTAssertNotNil(replied)
        XCTAssertLessThan(deleted ?? .max, replied ?? .min, "as soon as it is read: before it is used, and before the reply")
        let left = await store.records[answer.name]
        XCTAssertNil(left)
        try await eventually("the card says signed in") { await card("signed_in") != nil }
        harness.current?.release()
    }

    func testAnAnswerIsDeletedEvenWhenIPhonesAreNotAllowed() async throws {
        await sync.stop()
        UserDefaults(suiteName: suite)!.set(false, forKey: CloudSync.allowsPhonesKey)
        sync = makeSync()
        await sync.start()
        let answer = command(["type": "sign_in.respond", "id": "a1", "sign_in_id": "x", "attempt": 1, "username": "u", "password": "p"])
        await store.phoneSaves([answer])
        try await eventually("the answer deleted") { await store.records[answer.name] == nil }
        let replied = await reply(answer)
        XCTAssertNil(replied, "not answered: iPhones aren't allowed")
        XCTAssertTrue(browser.fills.isEmpty)
    }
}

// MARK: Nowhere else

/// A full sign-in, as Claude asks for it through Hench SDK's socket, answered from the phone over the local network and
/// then with a one-time code through iCloud: what the person sent reaches the browser and nothing else. Not an event,
/// a thread, a log line, a ledger, iCloud, a file, the planner's prompt, or the tool's result.
final class SignInRedactionTests: XCTestCase {
    private let username = "sam.redact@example.com"
    private let password = "Tr0ub4dor&3-horse"
    private let oneTimeCode = "K7Q-93X"
    private var secrets: [String] { [username, password, oneTimeCode, "K7Q93X", "Tr0ub4dor", "sam.redact"] }

    private func leaks(_ text: String) -> [String] { secrets.filter { text.contains($0) } }

    func testWhatTheySendReachesTheBrowserAndNothingElse() async throws {
        let started = Date()
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sr-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                             persistTasks: false))
        let browser = FakeBrowser(page: githubForm, after: [codeForm, nil])
        let relay = SignInRelay(filling: browser, settle: 0)
        SignInOperation.register(host.operations, relay: relay)
        let server = HenchServer(host: host)
        let socket = root.appendingPathComponent("s").path
        try server.listen(path: socket, policy: .sameUser)

        let harness = ScriptedHarness()
        let link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                                   version: "test", harness: harness, home: HenchHome(root: root.appendingPathComponent("home")), signIns: relay)
        await link.start()
        let phone = try await TestPhone(link)
        let store = MemoryCloudStore()
        let suite = "hench-signin-redaction-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let sync = CloudSync(coordinator: link, store: store, directory: root.appendingPathComponent("cloud"),
                             defaults: UserDefaults(suiteName: suite)!, timing: .init(window: 0.05, fetchEvery: 3600, renewEvery: 3600))
        await sync.start()

        // Claude asks, through the socket: first the password, then the code the site asks for next.
        harness.then(.init(updates: [.toolStarted(id: "c1", name: "mcp__hench__request_sign_in", input: ["reason": "To check your GitHub notifications"])],
                           waits: true))
        let sent = try await phone.request(["type": "message.send", "text": "Any GitHub notifications?"])
        XCTAssertNotNil((sent["data"] as? [String: Any])?["task_id"] as? String, "\(sent)")
        let tools = try await HostSocketTools(socketPath: socket).open()
        XCTAssertTrue(tools.definitions.contains { $0["name"]?.stringValue == "request_sign_in" }, "the planner is offered it")

        let first = Task { await tools.call("request_sign_in", input: ["reason": "To check your GitHub notifications"]) }
        let card = try await phone.event(where: kind("sign_in", "pending"))
        let answered = try await phone.request(["type": "sign_in.respond", "sign_in_id": card["sign_in_id"] as? String ?? "", "attempt": 1,
                                                "username": username, "password": password])
        XCTAssertEqual(answered["ok"] as? Bool, true, "\(answered)")
        let firstResult = await first.value
        XCTAssertFalse(firstResult.isError, firstResult.text)
        XCTAssertTrue(firstResult.text.contains("one-time code"), firstResult.text)

        let second = Task { await tools.call("request_sign_in", input: ["reason": "GitHub wants the code from your app"]) }
        var codeCard: JSONValue?
        for _ in 0..<250 where codeCard == nil {
            codeCard = await store.records(ofType: "Event").compactMap { try? JSONValue.parse($0.encrypted["json"] ?? "") }
                .first { $0["kind"]?.stringValue == "sign_in" && $0["status"]?.stringValue == "pending" && $0["fields"] == ["code"] }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let codeID = try XCTUnwrap(codeCard?["sign_in_id"]?.stringValue, "the code's card, in iCloud")
        let request: JSONValue = ["type": "sign_in.respond", "id": "c1", "sign_in_id": .string(codeID), "attempt": 1, "code": .string(oneTimeCode)]
        let command = CloudRecord(type: "Command", name: "command.\(link.server.macID).\(UUID().uuidString.lowercased())",
                                  plain: ["mac": .string(link.server.macID), "device": .string("phone-1"), "at": .date(Date())],
                                  encrypted: ["json": request.jsonString()])
        await store.phoneSaves([command])
        let secondResult = await second.value
        XCTAssertFalse(secondResult.isError, secondResult.text)
        XCTAssertTrue(secondResult.text.contains("Signed in to github.com"), secondResult.text)
        _ = try await phone.event(where: kind("sign_in", "signed_in"))

        // The browser got them all.
        XCTAssertEqual(browser.fills.first?.username, username)
        XCTAssertEqual(browser.fills.first?.password, password)
        XCTAssertEqual(browser.fills.last?.code, "K7Q93X")

        // Nothing else did.
        XCTAssertEqual(leaks(firstResult.text + secondResult.text), [], "the tool's results")
        let thread = try await phone.request(["type": "thread.get", "thread_id": "main"])
        let threadText = String(decoding: try JSONSerialization.data(withJSONObject: thread), as: UTF8.self)
        XCTAssertTrue(threadText.contains("Sign in to github.com"), threadText)
        XCTAssertEqual(leaks(threadText), [], "the thread")
        XCTAssertEqual(leaks(phone.received), [], "events pushed to the phone")
        XCTAssertEqual(leaks(harness.started.map(\.request).joined()), [], "the planner's prompt")
        let mirrored = await store.records.values.map { $0.encrypted.values.joined() + "\($0.plain)" }.joined()
        XCTAssertEqual(leaks(mirrored), [], "iCloud now")
        let ever = await store.log.compactMap { operation -> String? in
            if case .save(let record) = operation { return record.encrypted.values.joined() }
            return nil
        }.joined()
        XCTAssertEqual(leaks(ever), [], "anything the Mac ever saved to iCloud")
        let left = await store.records[command.name]
        XCTAssertNil(left, "the code's command is gone from iCloud")

        harness.current?.release()
        await tools.close()
        await sync.stop()
        phone.close()
        await link.stop()
        await server.shutdown()

        // Files: threads, ledgers, Hench Cloud's state, the planner's directory.
        let walk = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var files = 0
        for case let file as URL in walk.allObjects {
            guard let data = try? Data(contentsOf: file) else { continue }
            files += 1
            XCTAssertEqual(leaks(String(decoding: data, as: UTF8.self)), [], file.path)
        }
        XCTAssertGreaterThan(files, 0)
        let ledgers = FileManager.default.enumerator(atPath: root.appendingPathComponent("support/sessions").path)?.allObjects.count ?? 0
        XCTAssertGreaterThan(ledgers, 0, "the host kept its ledger of the calls, without them")

        // Log lines this process wrote.
        let logs = try OSLogStore(scope: .currentProcessIdentifier)
        let lines = try logs.getEntries(at: logs.position(date: started)).compactMap { $0 as? OSLogEntryLog }.map(\.composedMessage)
        XCTAssertEqual(leaks(lines.joined(separator: "\n")), [], "log lines")
    }
}

// MARK: In Hench's browser

/// The adapter over Hench's real browser (WebKit, off screen): a site that asks for a password and then a one-time
/// code, signed in to from the phone while the computer is locked.
@MainActor
final class BrowserSignInTests: XCTestCase {
    /// A site's sign-in: the password, then a code, then the dashboard. A wrong password leaves the same form.
    static let site = """
    <!doctype html><html><head><title>Sign in to Example</title></head><body>
    <form id="login" action="/session">
      <input id="user" name="login" type="text" autocomplete="username">
      <input id="pw" name="password" type="password">
      <input type="submit" value="Sign in">
    </form>
    <script>
      document.getElementById('login').addEventListener('submit', (event) => {
        event.preventDefault();
        if (document.getElementById('pw').value !== 'correct horse') return;
        document.title = 'Two-factor';
        document.body.innerHTML = '<form id="otp"><input id="code" name="otp" autocomplete="one-time-code" inputmode="numeric" maxlength="6"><input type="submit" value="Verify"></form>';
        document.getElementById('otp').addEventListener('submit', (again) => {
          again.preventDefault();
          if (document.getElementById('code').value !== '731905') return;
          document.title = 'Dashboard';
          document.body.innerHTML = '<h1>Welcome back</h1><input type="search" placeholder="Search">';
        });
      });
    </script>
    </body></html>
    """

    func testTheAdapterReadsTheFormAsFieldsAndFillsIt() async throws {
        _ = NSApplication.shared
        let browser = HenchBrowser(persistent: false)
        try await browser.load(html: Self.site, baseURL: URL(string: "https://www.example.com/login"))
        let adapter = BrowserSignIn { browser }
        let form = await adapter.signInFields()
        XCTAssertEqual(form?.host, "www.example.com")
        XCTAssertEqual(form?.username, true)
        XCTAssertEqual(form?.password, true)
        XCTAssertEqual(form?.code, false)
        let after = try await adapter.fillSignIn(username: "sam@example.com", password: "correct horse", code: nil)
        XCTAssertEqual(after.title, "Two-factor")
        let code = await adapter.signInFields()
        XCTAssertEqual(code.map { [$0.username, $0.password, $0.code] }, [false, false, true])
    }

    func testThePageTellsClaudeToAskThePhoneAndTheComputerOnlyAsAFallback() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-browser-hint-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = HenchBrowser(persistent: false)
        try await browser.load(html: Self.site, baseURL: URL(string: "https://www.example.com/login"))
        var hints: [String] = []
        for phoneSignIn in [true, false] {
            let host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support-\(phoneSignIn)"), loadSettings: false,
                                                 startKillSwitch: false, persistTasks: false))
            BrowserOperations.register(host.operations, phoneSignIn: phoneSignIn) { browser }
            let read = try XCTUnwrap(host.operations.operation(named: BrowserOperations.read))
            let context = host.context(caller: Caller(.local, name: "test"), session: "s", asksForRisks: false, approvalTimeout: 5)
            hints.append(try await read.handler(Arguments([:]), context).structured["sign_in"]?.stringValue ?? "")
        }
        XCTAssertTrue(hints[0].contains("request_sign_in"), hints[0])
        XCTAssertTrue(hints[0].contains("passkey") && hints[0].contains("Window › Hench's Browser"), "the computer, as the fallback")
        XCTAssertFalse(hints[1].contains("request_sign_in"), "no phone to ask: the computer")
    }

    func testSigningInFromThePhoneWorksWhileTheComputerIsLocked() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-browser-signin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = HenchBrowser(persistent: false)
        try await browser.load(html: Self.site, baseURL: URL(string: "https://www.example.com/login"))
        let relay = SignInRelay(filling: BrowserSignIn { browser }, settle: 0.2)
        let host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                             persistTasks: false))
        SignInOperation.register(host.operations, relay: relay)
        let screen = TestScreen(locked: true)
        let harness = ScriptedHarness()
        let link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                                   version: "test", harness: harness, home: HenchHome(root: root.appendingPathComponent("home")),
                                   screen: screen, signIns: relay)
        await link.start()
        let phone = try await TestPhone(link)
        defer { phone.close() }

        harness.then(.init(updates: [.toolStarted(id: "c1", name: "mcp__hench__request_sign_in", input: ["reason": "To check your orders"])],
                           waits: true))
        _ = try await phone.request(["type": "message.send", "text": "Did my order ship?"])
        XCTAssertTrue(harness.started.first?.request.contains("locked") == true, "the planner was told the computer is locked")
        let operation = try XCTUnwrap(host.operations.operation(named: SignInOperation.name))
        XCTAssertFalse(operation.spec.needsScreen, "signing in needs no screen")
        let context = OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                                       policy: PolicyEngine(config: HostConfig()) { _ in nil })
        let call = { (reason: String) in
            Task { try await operation.handler(Arguments(["reason": .string(reason)]), context).structured }
        }

        // The password, then the code the site asks for next.
        let first = call("To check your orders")
        let card = try await phone.event(where: kind("sign_in", "pending"))
        XCTAssertEqual(card["title"] as? String, "Sign in to example.com")
        XCTAssertEqual(card["fields"] as? [String], ["username", "password"])
        _ = try await phone.request(["type": "sign_in.respond", "sign_in_id": card["sign_in_id"] as? String ?? "", "attempt": 1,
                                     "username": "sam@example.com", "password": "correct horse"])
        let sent = try await first.value
        XCTAssertEqual(sent["signed_in"], false)
        XCTAssertTrue(sent["message"]?.stringValue?.contains("one-time code") == true, "\(sent)")

        let second = call("Example wants the code from your app")
        let codeCard = try await phone.event { $0["kind"] as? String == "sign_in" && $0["status"] as? String == "pending"
            && ($0["fields"] as? [String]) == ["code"] }
        XCTAssertEqual(codeCard["title"] as? String, "Enter the code for example.com")
        _ = try await phone.request(["type": "sign_in.respond", "sign_in_id": codeCard["sign_in_id"] as? String ?? "", "attempt": 1,
                                     "code": "731 905"])
        let signedIn = try await second.value
        XCTAssertEqual(signedIn, ["signed_in": true, "site": "example.com", "message": "Signed in to example.com."])
        XCTAssertEqual(browser.title, "Dashboard")
        XCTAssertTrue(screen.isLocked)
        let waiting = phone.received.contains("\"waiting\"")
        XCTAssertFalse(waiting, "nothing waited for an unlock")

        harness.current?.release()
        await link.stop()
    }
}
