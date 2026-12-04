import HostEngine
import HostKit
import Security
import XCTest
@testable import HenchLink

final class CertificateTests: XCTestCase {
    func testTheSelfSignedCertificateIsValidAndCarriesTheKey() throws {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256]
        let key = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let der = try SelfSignedCertificate.make(key: key, commonName: "Hench Link")
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, der as CFData), "the DER must parse as a certificate")
        XCTAssertEqual(SecCertificateCopySubjectSummary(certificate) as String?, "Hench Link")
        let certified = try XCTUnwrap(SecCertificateCopyKey(certificate))
        XCTAssertEqual(SecKeyCopyExternalRepresentation(certified, nil) as Data?, SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil) as Data?)
        // Self-signed: the signature over the certificate verifies with its own key.
        let policy = SecPolicyCreateBasicX509()
        var trust: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(certificate, policy, &trust), errSecSuccess)
        SecTrustSetAnchorCertificates(trust!, [certificate] as CFArray)
        XCTAssertTrue(SecTrustEvaluateWithError(trust!, nil))
        let fingerprint = LinkIdentity.fingerprint(of: der)
        XCTAssertEqual(fingerprint.count, 43, "SHA-256, base64url without padding")
        XCTAssertFalse(fingerprint.contains("=") || fingerprint.contains("+") || fingerprint.contains("/"))
    }

    func testDEREncodesLengthsIntegersAndIdentifiers() {
        XCTAssertEqual(DER.length(5), Data([5]))
        XCTAssertEqual(DER.length(200), Data([0x81, 200]))
        XCTAssertEqual(DER.length(300), Data([0x82, 0x01, 0x2C]))
        XCTAssertEqual(DER.integer(Data([0x80])), Data([0x02, 0x02, 0x00, 0x80]), "a high bit gets a leading zero")
        XCTAssertEqual(DER.integer(Data([0, 0, 5])), Data([0x02, 0x01, 0x05]))
        XCTAssertEqual(DER.oid("1.2.840.10045.2.1"), Data([0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]))
    }
}

final class PairingStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("hench-link-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let phone: [String: Any] = ["id": "device-1", "name": "Test iPhone", "model": "iPhone17,1", "os": "iOS 27.2", "app_version": "1.0.0"]

    func testACodePairsOnceAndTheTokenAuthenticates() throws {
        let store = PairingStore(directory: directory)
        let code = store.newCode().code
        let (device, token) = try store.pair(code: code, device: phone, address: "10.0.0.2")
        XCTAssertEqual(device.name, "Test iPhone")
        XCTAssertNotEqual(device.tokenHash, token, "only a hash is kept")
        XCTAssertThrowsError(try store.pair(code: code, device: phone, address: "10.0.0.2"), "a code works once")
        XCTAssertEqual(try store.authenticate(deviceID: "device-1", token: token, address: "10.0.0.2").id, "device-1")
        XCTAssertThrowsError(try store.authenticate(deviceID: "device-1", token: token + "x", address: "10.0.0.2"))
        // Kept across restarts, without the token.
        let reloaded = PairingStore(directory: directory)
        XCTAssertEqual(try reloaded.authenticate(deviceID: "device-1", token: token, address: "10.0.0.2").name, "Test iPhone")
        let file = try String(contentsOf: directory.appendingPathComponent("devices.json"), encoding: .utf8)
        XCTAssertFalse(file.contains(token))
        let mode = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("devices.json").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testCodesExpireAndRevokedDevicesAreRefused() throws {
        var now = Date()
        let store = PairingStore(directory: directory, now: { now })
        let code = store.newCode().code
        now = now.addingTimeInterval(PairingStore.codeLifetime + 1)
        XCTAssertThrowsError(try store.pair(code: code, device: phone, address: "a")) { XCTAssertEqual(($0 as? LinkError)?.code, "pairing_expired") }
        let (_, token) = try store.pair(code: store.newCode().code, device: phone, address: "a")
        store.revoke("device-1")
        XCTAssertThrowsError(try store.authenticate(deviceID: "device-1", token: token, address: "a"))
    }

    func testRepeatedFailuresFromOneAddressAreBlockedForAMinute() throws {
        var now = Date()
        let store = PairingStore(directory: directory, now: { now })
        let (_, token) = try store.pair(code: store.newCode().code, device: phone, address: "good")
        for _ in 0..<PairingStore.failureLimit { _ = try? store.authenticate(deviceID: "device-1", token: "wrong", address: "bad") }
        XCTAssertThrowsError(try store.authenticate(deviceID: "device-1", token: token, address: "bad"), "blocked even with the right token")
        XCTAssertNoThrow(try store.authenticate(deviceID: "device-1", token: token, address: "good"), "other addresses are not blocked")
        now = now.addingTimeInterval(61)
        XCTAssertNoThrow(try store.authenticate(deviceID: "device-1", token: token, address: "bad"))
    }
}

final class PlannerStreamTests: XCTestCase {
    private func lines(_ objects: [JSONValue]) -> [String] { objects.map { $0.jsonString() } }

    func testTextStreamsAndToolCallsArriveWhole() {
        var parser = PlannerStreamParser()
        let input: [JSONValue] = [
            ["type": "system", "subtype": "init", "mcp_servers": [["name": "hench", "status": "connected"]]],
            ["type": "stream_event", "event": ["type": "message_start", "message": ["id": "m1"]]],
            ["type": "stream_event", "event": ["type": "content_block_start", "index": 0, "content_block": ["type": "text"]]],
            ["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Opening "]]],
            ["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Mail."]]],
            ["type": "stream_event", "event": ["type": "content_block_stop", "index": 0]],
            ["type": "assistant", "message": ["id": "m1", "content": [
                ["type": "text", "text": "Opening Mail."],
                ["type": "tool_use", "id": "t1", "name": "mcp__hench__app_open", "input": ["app": "Mail"]],
            ]]],
            ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "{\"pid\":42}"]]]],
            ["type": "result", "subtype": "success", "is_error": false, "result": "Done."],
        ]
        let updates = lines(input).flatMap { parser.consume($0) }
        XCTAssertEqual(updates, [
            .started(henchConnected: true),
            .textStarted(id: "m1-0"), .textDelta(id: "m1-0", text: "Opening "), .textDelta(id: "m1-0", text: "Mail."),
            .textEnded(id: "m1-0", text: "Opening Mail."),
            .toolStarted(id: "t1", name: "mcp__hench__app_open", input: ["app": "Mail"]),
            .toolFinished(id: "t1", output: "{\"pid\":42}", isError: false),
            .finished(result: "Done.", error: nil),
        ])
        XCTAssertTrue(parser.didFinish)
    }

    func testUnstreamedTextIsShownWholeAndErrorsAreReported() {
        var parser = PlannerStreamParser()
        let input: [JSONValue] = [
            ["type": "assistant", "message": ["id": "m2", "content": [["type": "text", "text": "Hi"]]]],
            ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t9", "is_error": true,
                                                       "content": [["type": "text", "text": "act: no such element"]]]]]],
            ["type": "result", "subtype": "error_max_turns", "is_error": true],
        ]
        XCTAssertEqual(lines(input).flatMap { parser.consume($0) }, [
            .textStarted(id: "m2-0"), .textDelta(id: "m2-0", text: "Hi"), .textEnded(id: "m2-0", text: "Hi"),
            .toolFinished(id: "t9", output: "act: no such element", isError: true),
            .finished(result: nil, error: "The task took more steps than allowed and was stopped."),
        ])
        XCTAssertEqual(parser.consume("not json"), [])
    }

    func testThePlannerOnlyGetsToolsPolicyCanJudge() {
        let configuration = PlannerConfiguration(claudePath: "/bin/claude", henchExecutable: "/Apps/Hench \"x\".app/Hench",
                                                 workingDirectory: URL(fileURLWithPath: "/tmp"))
        let arguments = configuration.arguments(session: "s-1", resume: false)
        XCTAssertTrue(arguments.contains("mcp__hench__act"))
        for denied in ["shell_run", "run_script", "safari_js", "session_allow_risks", "script_call"] {
            XCTAssertFalse(PlannerConfiguration.allowedTools.contains(denied))
            XCTAssertTrue(arguments.contains("mcp__hench__\(denied)"), "\(denied) is named as disallowed")
        }
        XCTAssertTrue(Set(PlannerConfiguration.allowedTools).isDisjoint(with: PlannerConfiguration.deniedTools))
        let mcp = arguments[arguments.firstIndex(of: "--mcp-config")! + 1]
        let parsed = try? JSONSerialization.jsonObject(with: Data(mcp.utf8)) as? [String: Any]
        XCTAssertEqual(((parsed?["mcpServers"] as? [String: Any])?["hench"] as? [String: Any])?["command"] as? String, "/Apps/Hench \"x\".app/Hench")
        XCTAssertEqual(Array(arguments.suffix(2)), ["--session-id", "s-1"])
        XCTAssertEqual(Array(configuration.arguments(session: "s-1", resume: true).suffix(2)), ["--resume", "s-1"])
        XCTAssertNil(configuration.environment()["ANTHROPIC_API_KEY"], "the subscription unless a key is given")
        var keyed = configuration
        keyed.apiKey = "sk-test"
        XCTAssertEqual(keyed.environment()["ANTHROPIC_API_KEY"], "sk-test")
    }
}

final class StepDescriberTests: XCTestCase {
    func testStepsReadAsPlainSentencesAndNameWhatTheyTouch() {
        var describer = StepDescriber(lookUpApp: { $0 == 42 ? ("Mail", "com.apple.mail") : nil })
        XCTAssertEqual(describer.describe(tool: "mcp__hench__app_open", input: ["app": "com.apple.mail"]).title, "Opening Mail")
        let look = describer.describe(tool: "mcp__hench__observe", input: ["pid": 42])
        XCTAssertEqual(look.title, "Looking at Mail")
        XCTAssertEqual(look.foldKey, "look:42")
        XCTAssertEqual(look.app, LinkApp(name: "Mail", bundleID: "com.apple.mail", pid: 42))
        describer.learn(tool: "mcp__hench__observe", input: ["pid": 42], output: [
            "snapshot": "s3", "pid": 42, "window_id": 77, "application": "Mail", "window": "New Message",
            "elements": [["id": "ax_1", "role": "AXButton", "name": "Send"], ["id": "ax_2", "role": "AXTextField", "name": "Subject"]],
        ])
        let click = describer.describe(tool: "mcp__hench__act", input: ["snapshot": "s3", "action": "CLICK", "element": "ax_1"])
        XCTAssertEqual(click.title, "Clicking “Send”")
        XCTAssertEqual(click.windowID, 77)
        XCTAssertNil(click.foldKey)

        let mail = LinkApp(name: "Mail", bundleID: "com.apple.mail")
        let search = describer.describe(tool: "mcp__hench__email_search", input: ["query": "sam"])
        XCTAssertEqual(search.title, "Searching your email for “sam”")
        XCTAssertEqual(search.app, mail)
        XCTAssertEqual(search.foldKey, "email")
        XCTAssertEqual(describer.describe(tool: "email_search", input: [:]).title, "Checking your email")
        XCTAssertEqual(describer.describe(tool: "email_send", input: ["to": ["sam@example.com"], "subject": "Lunch"]),
                       StepDescriber.Step(title: "Sending to sam@example.com", detail: "Lunch", app: mail, windowID: nil, foldKey: nil))
        XCTAssertEqual(describer.describe(tool: "email_read", input: ["id": "m1.abc"]).title, "Reading an email")
        describer.learn(tool: "mcp__hench__email_search", input: ["query": "sam"], output: [
            "messages": [["id": "m1.abc", "from": "Sam Lee <sam@example.com>", "to": ["Robin <me@gmail.com>"], "subject": "Lunch?"]], "more": false,
        ])
        XCTAssertEqual(describer.describe(tool: "email_read", input: ["id": "m1.abc"]).title, "Reading “Lunch?”")
        XCTAssertEqual(describer.describe(tool: "email_reply", input: ["id": "m1.abc", "body": "Sure"]),
                       StepDescriber.Step(title: "Replying to Sam Lee", detail: "Lunch?", app: mail, windowID: nil, foldKey: nil))
        XCTAssertEqual(describer.describe(tool: "email_send", input: ["to": ["sam@example.com", "Kim <kim@example.com>"]]).title,
                       "Sending to Sam Lee and 1 more", "names learned from earlier results")
        XCTAssertEqual(describer.describe(tool: "email_draft", input: ["reply_to": "m1.abc", "body": "Maybe"]).title, "Drafting a reply to Sam Lee")
        XCTAssertEqual(describer.describe(tool: "web_search", input: ["query": "weather in Lisbon"]).title, "Searching the web for “weather in Lisbon”")
        let type = describer.describe(tool: "mcp__hench__act", input: ["snapshot": "s3", "action": "TYPE_TEXT", "element": "ax_2", "value": "Dinner Friday"])
        XCTAssertEqual(type.title, "Typing in “Subject”")
        XCTAssertEqual(type.detail, "Dinner Friday")
        XCTAssertEqual(describer.describe(tool: "mcp__hench__act", input: ["snapshot": "s3", "action": "HOTKEY", "hotkey": "MOD+SHIFT+ENTER"]).title,
                       "Pressing ⇧⌘↩")
        XCTAssertEqual(describer.describe(tool: "mcp__hench__run_command", input: ["pid": 42, "path": ["File", "Save"]]).title, "Choosing File › Save")
        XCTAssertEqual(describer.describe(tool: "mcp__hench__open_url", input: ["url": "https://www.example.com/cart"]).title, "Opening example.com")
        XCTAssertEqual(describer.window(of: ["snapshot": "s3"], output: nil)?.windowID, 77)
    }

    func testApprovalsReadAsQuestionsAboutWhatWillHappen() {
        XCTAssertEqual(ApprovalText.title(risks: ["send"], app: "Mail"), "Send in Mail?")
        XCTAssertEqual(ApprovalText.title(risks: ["close", "purchase"], app: "Safari"), "Buy in Safari?")
        XCTAssertEqual(ApprovalText.title(risks: ["delete"], app: nil), "Delete?")
        XCTAssertEqual(ApprovalText.detail(subject: ApprovalSubject(appName: "Mail", control: "Send"), op: "act", windowTitle: "Re: dinner"),
                       "Clicks “Send” in “Re: dinner”")
        XCTAssertEqual(ApprovalText.detail(subject: ApprovalSubject(chord: "MOD+ENTER"), op: "press", windowTitle: nil), "Presses ⌘↩")
        XCTAssertEqual(ApprovalText.detail(subject: ApprovalSubject(appName: "Gmail", action: "Email to sam@example.com: “Lunch”. Hi"),
                                           op: "email_send", windowTitle: nil), "Email to sam@example.com: “Lunch”. Hi",
                       "an operation's own description of the action comes first")
        XCTAssertEqual(ApprovalText.detail(subject: ApprovalSubject(appName: "Pages"), op: "app_quit", windowTitle: nil), "Quits Pages")
    }

    func testEventsWithTheSameIDReplaceTheirEarlierVersion() {
        var thread = LinkThread(title: "Email Sam")
        var step = LinkEvent(id: "t-step-1", kind: "step", taskID: "t")
        step.status = "running"
        let first = thread.upsert(step)
        step.status = "done"
        let second = thread.upsert(step)
        XCTAssertEqual(thread.events.count, 1)
        XCTAssertEqual(thread.events[0].status, "done")
        XCTAssertGreaterThan(second.seq, first.seq)
        XCTAssertNil(thread.wire["planner_session"], "phones never see the Claude session")
        let encoded = String(decoding: try! JSONEncoder().encode(second), as: UTF8.self)
        XCTAssertTrue(encoded.contains("\"task_id\":\"t\""))
        XCTAssertFalse(encoded.contains("approval_id"), "absent fields are left out")
    }

    func testTailscaleAddressesAreRecognised() {
        XCTAssertTrue(LinkAddresses.isTailscale("100.101.5.9"))
        XCTAssertFalse(LinkAddresses.isTailscale("100.20.5.9"))
        XCTAssertFalse(LinkAddresses.isTailscale("192.168.1.4"))
    }
}
