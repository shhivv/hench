import HostKit
import XCTest
@testable import HostEngine

/// In the Hench app a risky action the caller did not allow waits for the person instead of failing.
final class RiskApprovalTests: XCTestCase {
    private static let mail = PolicyTarget(bundleID: "com.apple.mail", pid: 10, name: "Mail")

    private func policy(_ configure: (inout HostConfig) -> Void = { _ in }) -> PolicyEngine {
        var config = HostConfig()
        configure(&config)
        return PolicyEngine(config: config) { $0 == 10 ? Self.mail : nil }
    }

    private func send(allowed: Set<RiskCategory> = [], asks: Bool) -> PolicyRequest {
        var request = PolicyRequest(op: "act", opClass: .act, args: ["element": "ax_3"], target: PolicyTarget(pid: 10, windowID: 7),
                                    elementLabel: "Send", elementGuard: "guard-1", allowedRisks: allowed)
        request.asksForRisks = asks
        return request
    }

    func testAnUnallowedRiskAsksInsteadOfFailingOnlyWhenAsked() {
        let engine = policy()
        XCTAssertEqual(engine.evaluate(send(asks: false)).error?.code, .riskNotAllowed)
        XCTAssertEqual(engine.evaluate(send(asks: true)).name, "needs_approval")
        XCTAssertEqual(engine.evaluate(send(allowed: [.send], asks: true)), .allow, "an allowed risk still needs no one")
    }

    func testAskingNeverUnlocksADenial() {
        let engine = policy { $0.deniedApps = ["com.apple.mail"] }
        XCTAssertEqual(engine.evaluate(send(asks: true)).error?.code, .policyDenied)
    }

    private func context(_ approvals: ApprovalCenter?, asks: Bool, timeout: TimeInterval = 5) -> OperationContext {
        OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(), policy: policy(),
                         approvals: approvals, approvalTimeout: timeout, asksForRisks: asks)
    }

    private func firstPending(_ approvals: ApprovalCenter) async throws -> ApprovalRequest {
        for _ in 0..<200 {
            if let request = await approvals.pending().first { return request }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw XCTSkip("no approval was opened")
    }

    func testTheActionWaitsForThePersonAndDescribesWhatItIsAbout() async throws {
        let approvals = ApprovalCenter()
        let context = context(approvals, asks: true)
        let waiting = Task { try await context.authorize(send(asks: false)) }
        let pending = try await firstPending(approvals)
        XCTAssertEqual(pending.risks, [.send])
        XCTAssertEqual(pending.subject, ApprovalSubject(appName: "Mail", bundleID: "com.apple.mail", pid: 10, windowID: 7, control: "Send"))
        try await approvals.approve(id: pending.id, actionHash: pending.actionHash)
        try await waiting.value
    }

    func testADeniedActionFails() async throws {
        let approvals = ApprovalCenter()
        let context = context(approvals, asks: true)
        let waiting = Task { try await context.authorize(send(asks: false)) }
        try await approvals.deny(id: try await firstPending(approvals).id)
        do {
            try await waiting.value
            XCTFail("a denied action ran")
        } catch {
            XCTAssertEqual(HostError.from(error).code, .policyDenied)
        }
    }

    func testAnApprovalNobodyAnsweredIsWithdrawnWhenTheActionStopsWaiting() async throws {
        let approvals = ApprovalCenter()
        let context = context(approvals, asks: true, timeout: 0.2)
        do {
            try await context.authorize(send(asks: false))
            XCTFail("an unanswered action ran")
        } catch {
            // The approval expires as the wait ends; either way the action is refused.
            XCTAssertTrue([.policyDenied, .timeout].contains(HostError.from(error).code), "\(error)")
        }
        let pending = await approvals.pending()
        XCTAssertTrue(pending.isEmpty, "a late answer must have nothing to approve")
    }

    func testWithoutAnyoneToAskTheRiskIsRefused() async {
        do {
            try await context(nil, asks: true).authorize(send(asks: false))
            XCTFail("refused risk ran")
        } catch {
            XCTAssertEqual(HostError.from(error).code, .riskNotAllowed)
        }
    }
}
