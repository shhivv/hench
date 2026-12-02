import Foundation
import HostKit
import XCTest
@testable import HostEngine

/// Accepts only the signature "good", and remembers what it was asked.
private struct FakeVerifier: ApprovalVerifier {
    let seen = Recorder<String?>()
    func verify(_ request: ApprovalRequest, signature: String?) async -> Bool {
        seen.append(signature)
        return signature == "good"
    }
}

final class ApprovalCenterTests: XCTestCase {
    private func code(_ error: Error) -> HostError.Code? { (error as? HostError)?.code }

    func testApprovingWithTheActionHashWakesEveryWaiter() async throws {
        let center = ApprovalCenter()
        let request = await center.request(taskID: "t1", actionHash: "hash-1", summary: "Send the email", risks: [.send])
        async let first = center.waitForDecision(id: request.id)
        async let second = center.waitForDecision(id: request.id)
        await waitUntil { await center.pending().count == 1 }
        try await center.approve(id: request.id, actionHash: "hash-1")
        let decisions = try await [first, second]
        XCTAssertEqual(decisions, [.approved, .approved])
        let pending = await center.pending()
        XCTAssertTrue(pending.isEmpty)
        let decided = try await center.waitForDecision(id: request.id)
        XCTAssertEqual(decided, .approved, "a decided approval answers at once")
    }

    func testAnApprovalForAnotherActionIsRefused() async throws {
        let center = ApprovalCenter()
        let request = await center.request(taskID: "t1", actionHash: "hash-1", summary: "Send")
        do {
            try await center.approve(id: request.id, actionHash: "hash-2")
            XCTFail("approved a different action")
        } catch { XCTAssertEqual(code(error), .approvalMismatch) }
        let pending = await center.pending(taskID: "t1")
        XCTAssertEqual(pending.map(\.id), [request.id], "still waiting for the right approval")
    }

    func testDenyAndDoubleDecisions() async throws {
        let center = ApprovalCenter()
        let request = await center.request(taskID: nil, actionHash: "h", summary: "Delete")
        try await center.deny(id: request.id)
        let decision = try await center.waitForDecision(id: request.id)
        XCTAssertEqual(decision, .denied)
        do {
            try await center.approve(id: request.id, actionHash: "h")
            XCTFail("approved after a denial")
        } catch { XCTAssertEqual(code(error), .staleState) }
        do {
            try await center.deny(id: "missing")
            XCTFail()
        } catch { XCTAssertEqual(code(error), .notFound) }
    }

    func testApprovalsExpire() async throws {
        let center = ApprovalCenter(defaultTTL: 60)
        let request = await center.request(taskID: "t", actionHash: "h", summary: "Buy", ttl: 0.05)
        let decision = try await center.waitForDecision(id: request.id)
        XCTAssertEqual(decision, .expired)
        do {
            try await center.approve(id: request.id, actionHash: "h")
            XCTFail("approved an expired request")
        } catch { XCTAssertEqual(code(error), .approvalExpired) }
    }

    func testWaitingCanTimeOutWithoutDeciding() async throws {
        let center = ApprovalCenter()
        let request = await center.request(taskID: "t", actionHash: "h", summary: "Send")
        do {
            _ = try await center.waitForDecision(id: request.id, timeout: 0.05)
            XCTFail("expected a timeout")
        } catch { XCTAssertEqual(code(error), .timeout) }
        let decision = await center.decision(for: request.id)
        XCTAssertNil(decision)
    }

    func testWaitingIsCancellable() async throws {
        let center = ApprovalCenter()
        let request = await center.request(taskID: "t", actionHash: "h", summary: "Send")
        let waiter = Task { try await center.waitForDecision(id: request.id) }
        try await Task.sleep(nanoseconds: 20_000_000)
        let start = Date()
        waiter.cancel()
        do {
            _ = try await waiter.value
            XCTFail("expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        let decision = await center.decision(for: request.id)
        XCTAssertNil(decision, "cancelling a wait does not decide")
    }

    func testCancellingTheApprovalWakesWaiters() async throws {
        let center = ApprovalCenter()
        let request = await center.request(taskID: "t", actionHash: "h", summary: "Send")
        async let decision = center.waitForDecision(id: request.id)
        try await Task.sleep(nanoseconds: 10_000_000)
        await center.cancel(id: request.id)
        let result = try await decision
        XCTAssertEqual(result, .cancelled)
    }

    func testTheVerifierChecksSignatures() async throws {
        let verifier = FakeVerifier()
        let center = ApprovalCenter(verifier: verifier)
        let request = await center.request(taskID: "t", actionHash: "h", summary: "Pay")
        do {
            try await center.approve(id: request.id, actionHash: "h", signature: "forged")
            XCTFail("accepted a forged signature")
        } catch { XCTAssertEqual(code(error), .permissionDenied) }
        try await center.approve(id: request.id, actionHash: "h", signature: "good")
        XCTAssertEqual(verifier.seen.values, ["forged", "good"])
        let decision = await center.decision(for: request.id)
        XCTAssertEqual(decision, .approved)
    }

    func testTheVerifierIsNotAskedAboutTheWrongAction() async throws {
        let verifier = FakeVerifier()
        let center = ApprovalCenter(verifier: verifier)
        let request = await center.request(taskID: "t", actionHash: "h", summary: "Pay")
        _ = try? await center.approve(id: request.id, actionHash: "other", signature: "good")
        XCTAssertTrue(verifier.seen.values.isEmpty)
    }

    func testSummariesAreRedacted() async {
        let center = ApprovalCenter()
        let request = await center.request(taskID: "t", actionHash: "h", summary: "Type hunter2 into Password", secrets: ["hunter2"])
        XCTAssertEqual(request.summary, "Type [secret] into Password")
        let stored = await center.get(request.id)
        XCTAssertEqual(stored?.summary, "Type [secret] into Password")
        let json = try? JSONValue.encode(request)
        XCTAssertNotNil(json?["action_hash"])
        XCTAssertNotNil(json?["expires_at_ms"])
    }
}
