import Foundation
import HostKit
import Security
import XCTest
@testable import HostEngine

/// Secrets from a dictionary keyed "service/account".
struct FakeSecrets: SecretStore {
    var items: [String: String]
    func password(service: String, account: String) throws -> String {
        guard let value = items["\(service)/\(account)"] else { throw HostError(.secretUnavailable, "missing") }
        return value
    }
}

final class StepResolverTests: XCTestCase {
    let resolver = StepResolver(secretStore: FakeSecrets(items: ["mail.example.com/me@example.com": "pa55word"]))

    private func code(_ error: Error) -> HostError.Code? { (error as? HostError)?.code }

    func testNestedReferencesResolveAnywhere() throws {
        let inputs = ResolvedInputs(values: ["name": "Ada", "count": 3])
        let outputs: [String: JSONValue] = ["find": ["rows": [["title": "First"], ["title": "Second", "ids": [7, 8]]]]]
        let args: [String: JSONValue] = [
            "to": ["$input": "name"],
            "list": [["$input": "count"], ["nested": ["$step": "find", "path": "rows.1.title"]]],
            "id": ["$step": "find", "path": "rows.1.ids.0"],
            "whole": ["$step": "find"],
            "plain": ["keep": "me"],
        ]
        let resolved = try resolver.resolve(args, inputs: inputs, stepOutputs: outputs).args
        XCTAssertEqual(resolved["to"], "Ada")
        XCTAssertEqual(resolved["list"], [3, ["nested": "Second"]])
        XCTAssertEqual(resolved["id"], 7)
        XCTAssertEqual(resolved["whole"], outputs["find"])
        XCTAssertEqual(resolved["plain"], ["keep": "me"])
    }

    func testSecretInputsAreReadFromTheKeychainAndReported() throws {
        let inputs = try resolver.resolveInputs(
            ["password": "keychain:mail.example.com/me@example.com", "pin": "1234", "user": "me", "note": "keychain:not/secret"],
            secretInputs: ["password", "pin"]
        )
        XCTAssertEqual(inputs.values["password"], "pa55word")
        XCTAssertEqual(inputs.values["note"], "keychain:not/secret", "only secret inputs may name the Keychain")
        XCTAssertEqual(Set(inputs.secrets), ["pa55word", "1234"])

        let resolved = try resolver.resolve(["text": ["$input": "password"], "who": ["$input": "user"]], inputs: inputs, stepOutputs: [:])
        XCTAssertEqual(resolved.args["text"], "pa55word")
        XCTAssertEqual(resolved.secrets, ["pa55word"], "only the secrets these args contain")
    }

    func testFailuresNameReferencesNeverValues() {
        let inputs = ResolvedInputs(values: ["password": "pa55word"], secretNames: ["password"], secrets: ["pa55word"])
        let cases: [[String: JSONValue]] = [
            ["x": ["$input": "missing"]],
            ["x": ["$step": "later"]],
            ["x": ["$step": "find", "path": "rows.9"]],
            ["x": ["$input": "password", "extra": true]],
            ["x": ["$step": 4]],
        ]
        for args in cases {
            XCTAssertThrowsError(try resolver.resolve(args, inputs: inputs, stepOutputs: ["find": ["rows": []]])) { error in
                XCTAssertEqual(code(error), .invalidArguments, "\(args)")
                XCTAssertFalse(String(describing: error).contains("pa55word"))
            }
        }
    }

    func testUnreadableSecretsFailWithTheInputName() {
        XCTAssertThrowsError(try resolver.resolveInputs(["password": "keychain:nowhere/nobody"], secretInputs: ["password"])) { error in
            XCTAssertEqual(code(error), .secretUnavailable)
            XCTAssertTrue((error as? HostError)?.message.contains("password") ?? false)
        }
        XCTAssertThrowsError(try resolver.resolveInputs(["password": "keychain:no-account"], secretInputs: ["password"])) { error in
            XCTAssertEqual(code(error), .invalidArguments)
        }
    }

    func testKeychainReferencesSplitAtTheLastSlash() {
        let url = KeychainReference("keychain:https://example.com/me")
        XCTAssertEqual(url?.service, "https://example.com")
        XCTAssertEqual(url?.account, "me")
        XCTAssertNil(KeychainReference("keychain:/me"))
        XCTAssertNil(KeychainReference("keychain:service/"))
        XCTAssertNil(KeychainReference("plain"))
    }

    func testTheHostsOwnKeychainItemsAreRefused() {
        for service in ["com.aero.claude", "com.hench.anything"] {
            XCTAssertThrowsError(try KeychainSecrets().password(service: service, account: "api-key")) { error in
                XCTAssertEqual(code(error), .policyDenied, service)
            }
        }
    }

    func testSpecProblemsFindBadReferencesBeforeRunning() {
        let spec = TaskSpec(goal: "g", inputs: ["name": "x"], steps: [
            StepSpec(id: "a", op: "observe", args: ["q": ["$input": "name"], "next": ["$step": "b"]]),
            StepSpec(id: "b", op: "act", args: ["v": ["$step": "a", "path": "x"], "w": ["$input": "nope"]]),
        ], verification: [CheckSpec(kind: "equals", args: ["actual": ["$step": "b"], "expected": 1])])
        let problems = StepResolver.problems(in: spec)
        XCTAssertEqual(problems.count, 2, "\(problems)")
        XCTAssertTrue(problems.contains { $0.contains("step b") })
        XCTAssertTrue(problems.contains { $0.contains("input nope") })
    }
}

/// Reads a real generic password from the login Keychain. The item has a unique service and is deleted afterwards.
final class KeychainSecretsLiveTests: XCTestCase {
    let service = "com.example.hench-tests.\(UUID().uuidString)"
    let account = "tester"
    let secret = "s3cret-\(UUID().uuidString)"

    override func setUpWithError() throws {
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(secret.utf8),
        ]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        try XCTSkipUnless(status == errSecSuccess, "No writable login Keychain here (OSStatus \(status))")
    }

    override func tearDown() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(query as CFDictionary)
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, nil), errSecItemNotFound, "the test item must not outlive the test")
    }

    func testResolvesAKeychainReference() throws {
        let resolver = StepResolver(secretStore: KeychainSecrets())
        let inputs = try resolver.resolveInputs(["password": .string("keychain:\(service)/\(account)")], secretInputs: ["password"])
        XCTAssertEqual(inputs.values["password"], .string(secret))
        XCTAssertEqual(inputs.secrets, [secret])
    }

    func testAMissingItemIsReportedWithoutPrompting() {
        XCTAssertThrowsError(try KeychainSecrets().password(service: service, account: "someone-else")) { error in
            XCTAssertEqual((error as? HostError)?.code, .secretUnavailable)
        }
    }
}

final class StepExpectationReferenceTests: XCTestCase {
    func testExpectMayCheckItsOwnStep() {
        let spec = TaskSpec(goal: "g", steps: [
            StepSpec(id: "sh", op: "shell_run", expect: [CheckSpec(kind: "equals", args: ["actual": ["$step": "sh", "path": "exit_code"], "expected": 0])]),
        ])
        XCTAssertEqual(StepResolver.problems(in: spec), [])
    }

    func testArgsMayNotUseTheirOwnStep() {
        let spec = TaskSpec(goal: "g", steps: [StepSpec(id: "a", op: "x", args: ["v": ["$step": "a"]])])
        XCTAssertEqual(StepResolver.problems(in: spec).count, 1)
    }
}
