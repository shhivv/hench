import Foundation
import HostKit
import XCTest
@testable import HostEngine

final class CheckRegistryTests: XCTestCase {
    var dir: TemporaryDirectory!
    let registry = CheckRegistry()

    override func setUp() { dir = TemporaryDirectory("checks") }
    override func tearDown() { dir.remove() }

    private func context(_ outputs: [String: JSONValue] = [:], secrets: [String] = []) -> CheckContext {
        CheckContext(stepOutputs: outputs, inputs: ResolvedInputs(values: ["who": "Ada"], secrets: secrets), registry: registry)
    }

    private func run(_ kind: String, _ args: [String: JSONValue], outputs: [String: JSONValue] = [:], secrets: [String] = []) async -> CheckResult {
        await registry.run(CheckSpec(kind: kind, args: args), context: context(outputs, secrets: secrets))
    }

    private func file(_ name: String, _ text: String) throws -> String {
        let url = dir.path(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    // MARK: Registry

    func testUnknownKindsFailClearly() async {
        let result = await run("window_exists", ["title": "x"])
        XCTAssertFalse(result.passed)
        XCTAssertTrue(result.message?.hasPrefix("unknown_check:") ?? false, result.message ?? "")
        XCTAssertTrue(result.message?.contains("file_exists") ?? false, "lists what is known")

        XCTAssertThrowsError(try registry.validate([CheckSpec(kind: "window_exists")])) { error in
            XCTAssertEqual((error as? HostError)?.code, .unknownCheck)
        }
        let nested = CheckSpec(kind: "all", args: ["checks": [["kind": "equals", "args": ["actual": 1, "expected": 1]], ["kind": "nope"]]])
        XCTAssertThrowsError(try registry.validate([nested]))
        XCTAssertThrowsError(try registry.validate([CheckSpec(kind: "not", args: [:])])) { error in
            XCTAssertEqual((error as? HostError)?.code, .invalidArguments)
        }
        XCTAssertNoThrow(try registry.validate([CheckSpec(kind: "not", args: ["check": ["kind": "file_exists", "args": ["path": "/x"]]])]))
        XCTAssertEqual(registry.kinds, ["all", "any", "equals", "file_contains", "file_exists", "file_matches_json", "not"])
    }

    func testRegisteredChecksGetResolvedArgumentsAndAreTimed() async {
        registry.register("app_running") { _, args, _ in
            try await Task.sleep(nanoseconds: 5_000_000)
            return CheckOutcome(passed: try args.string("app") == "Ada", observed: ["pid": 42], channel: ChannelUse(.data, "nsworkspace"))
        }
        let result = await run("app_running", ["app": ["$input": "who"]])
        XCTAssertTrue(result.passed)
        XCTAssertEqual(result.observed, ["pid": 42])
        XCTAssertEqual(result.channel?.mechanism, "nsworkspace")
        XCTAssertGreaterThanOrEqual(result.elapsedMs, 4)
        XCTAssertEqual(result.check.args["app"], ["$input": "who"], "the result keeps the check as written")
    }

    func testFailingAndHungEvaluatorsBecomeFailedResults() async {
        registry.register("boom") { _, _, _ in throw HostError(.appNotRunning, "Mail is not running") }
        let failed = await run("boom", [:])
        XCTAssertFalse(failed.passed)
        XCTAssertEqual(failed.message, "app_not_running: Mail is not running")

        registry.register("hang") { _, _, _ in
            try await Task.sleep(nanoseconds: 5_000_000_000)
            return CheckOutcome(passed: true)
        }
        let start = Date()
        let hung = await registry.run(CheckSpec(kind: "hang"), context: context(), timeout: 0.05)
        XCTAssertFalse(hung.passed)
        XCTAssertTrue(hung.message?.hasPrefix("timeout:") ?? false)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testObservedValuesAreRedacted() async throws {
        let path = try file("note.txt", "password: hunter2\n")
        let result = await run("file_contains", ["path": .string(path), "regex": "password: \\w+"], secrets: ["hunter2"])
        XCTAssertTrue(result.passed)
        XCTAssertEqual(result.observed, ["match": "password: [secret]"])
        let equal = await run("equals", ["actual": "hunter2", "expected": "x"], secrets: ["hunter2"])
        XCTAssertEqual(equal.observed, "[secret]")
    }

    // MARK: Logic

    func testEqualsOnStepOutputs() async {
        let outputs: [String: JSONValue] = ["save": ["path": "/tmp/a.txt", "rows": [["n": 1], ["n": 2]]]]
        let byPath = await run("equals", ["step": "save", "path": "rows.1.n", "expected": 2], outputs: outputs)
        XCTAssertTrue(byPath.passed)
        XCTAssertEqual(byPath.observed, 2)
        let byReference = await run("equals", ["actual": ["$step": "save", "path": "path"], "expected": "/tmp/a.txt"], outputs: outputs)
        XCTAssertTrue(byReference.passed)
        let wrong = await run("equals", ["step": "save", "path": "rows.0.n", "expected": 2], outputs: outputs)
        XCTAssertFalse(wrong.passed)
        XCTAssertEqual(wrong.observed, 1)
        let missing = await run("equals", ["step": "save", "path": "rows.5", "expected": 2], outputs: outputs)
        XCTAssertFalse(missing.passed)
        let folded = await run("equals", ["actual": "Report", "expected": "REPORT", "case_insensitive": true])
        XCTAssertTrue(folded.passed)
        let noStep = await run("equals", ["step": "later", "expected": 1], outputs: outputs)
        XCTAssertTrue(noStep.message?.hasPrefix("invalid_arguments") ?? false)
    }

    func testAllAnyAndNot() async {
        let yes: JSONValue = ["kind": "equals", "args": ["actual": 1, "expected": 1]]
        let no: JSONValue = ["kind": "equals", "args": ["actual": 1, "expected": 2]]
        let all = await run("all", ["checks": [yes, no, yes]])
        XCTAssertFalse(all.passed)
        XCTAssertEqual(all.observed?.arrayValue?.count, 2, "stops at the first failure")
        let allPass = await run("all", ["checks": [yes, yes]])
        XCTAssertTrue(allPass.passed)
        let any = await run("any", ["checks": [no, yes]])
        XCTAssertTrue(any.passed)
        let none = await run("any", ["checks": [no, no]])
        XCTAssertFalse(none.passed)
        let not = await run("not", ["check": no])
        XCTAssertTrue(not.passed)
        let notYes = await run("not", ["check": yes])
        XCTAssertFalse(notYes.passed)
        let empty = await run("all", ["checks": []])
        XCTAssertFalse(empty.passed, "an empty all is a mistake, not a pass")
    }

    func testNotDoesNotPassWhenItsCheckCannotRun() async {
        let unknown = await run("not", ["check": ["kind": "window_exists"]])
        XCTAssertFalse(unknown.passed)
        XCTAssertTrue(unknown.message?.contains("unknown_check") ?? false)
        let missingFile = await run("not", ["check": ["kind": "file_contains", "args": ["path": "/nonexistent/x", "text": "a"]]])
        XCTAssertFalse(missingFile.passed)
    }

    // MARK: Files

    func testFileExists() async throws {
        let path = try file("a.txt", "abc")
        let present = await run("file_exists", ["path": .string(path)])
        XCTAssertTrue(present.passed)
        XCTAssertEqual(present.observed, ["exists": true, "type": "file", "size": 3])
        let asDirectory = await run("file_exists", ["path": .string(path), "type": "directory"])
        XCTAssertFalse(asDirectory.passed)
        let folder = await run("file_exists", ["path": .string(dir.url.path), "type": "directory"])
        XCTAssertTrue(folder.passed)
        let absent = await run("file_exists", ["path": .string(path + ".missing"), "exists": false])
        XCTAssertTrue(absent.passed)
        let gone = await run("file_exists", ["path": .string(path + ".missing")])
        XCTAssertFalse(gone.passed)
    }

    func testFileContainsTextOrRegex() async throws {
        let path = try file("report.md", "# Q3 Report\nRevenue: 1,204\n")
        let text = await run("file_contains", ["path": .string(path), "text": "q3 report", "case_insensitive": true])
        XCTAssertTrue(text.passed)
        XCTAssertEqual(text.observed, ["match": "Q3 Report"])
        let regex = await run("file_contains", ["path": .string(path), "regex": "Revenue: [0-9,]+"])
        XCTAssertTrue(regex.passed)
        XCTAssertEqual(regex.observed, ["match": "Revenue: 1,204"])
        let miss = await run("file_contains", ["path": .string(path), "text": "Q4"])
        XCTAssertFalse(miss.passed)
        XCTAssertEqual(miss.observed?["length"], 27)
        let both = await run("file_contains", ["path": .string(path), "text": "a", "regex": "a"])
        XCTAssertTrue(both.message?.hasPrefix("invalid_arguments") ?? false)
        let badRegex = await run("file_contains", ["path": .string(path), "regex": "("])
        XCTAssertTrue(badRegex.message?.hasPrefix("invalid_arguments") ?? false)
        let missing = await run("file_contains", ["path": "/nonexistent/x.md", "text": "a"])
        XCTAssertTrue(missing.message?.hasPrefix("not_found") ?? false)
    }

    func testFileMatchesJSON() async throws {
        let path = try file("out.json", #"{"name": "Report", "rows": [{"id": 1, "ok": true}, {"id": 2, "ok": false}], "meta": {"v": 3}}"#)
        let subset = await run("file_matches_json", ["path": .string(path), "expected": ["name": "Report", "meta": [:]]])
        XCTAssertTrue(subset.passed)
        let nested = await run("file_matches_json", ["path": .string(path), "json_path": "rows.1", "expected": ["ok": false]])
        XCTAssertTrue(nested.passed)
        XCTAssertEqual(nested.observed, ["id": 2, "ok": false])
        let arrays = await run("file_matches_json", ["path": .string(path), "json_path": "rows", "expected": [["id": 1]]])
        XCTAssertFalse(arrays.passed, "arrays match element by element")
        let exact = await run("file_matches_json", ["path": .string(path), "json_path": "meta", "expected": ["v": 3], "mode": "exact"])
        XCTAssertTrue(exact.passed)
        let notExact = await run("file_matches_json", ["path": .string(path), "expected": ["name": "Report"], "mode": "exact"])
        XCTAssertFalse(notExact.passed)
        let notJSON = await run("file_matches_json", ["path": .string(try file("x.txt", "hello")), "expected": [:]])
        XCTAssertFalse(notJSON.passed)
        XCTAssertEqual(notJSON.message, "The file is not JSON")
    }

    func testContentChecksStayOutOfSecretStores() async throws {
        let ssh = await run("file_contains", ["path": "~/.ssh/id_ed25519", "regex": "."])
        XCTAssertFalse(ssh.passed)
        XCTAssertTrue(ssh.message?.hasPrefix("protected_target") ?? false, ssh.message ?? "")
        XCTAssertNil(ssh.observed)

        let path = try file("private.txt", "x")
        let strict = CheckRegistry(fileReadGuard: { $0.hasSuffix("private.txt") ? HostError(.policyDenied, "no") : nil })
        let refused = await strict.run(CheckSpec(kind: "file_contains", args: ["path": .string(path), "text": "x"]),
                                       context: CheckContext(registry: strict))
        XCTAssertEqual(refused.message, "policy_denied: no")
    }
}
