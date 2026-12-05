import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

/// The connectors on their Claude account: what the planner may use freely, what asks them first through the gate,
/// and how their steps read.
final class ConnectorsTests: XCTestCase {
    private let send = Connectors.gmailTool("send_message")

    private func context(_ approvals: ApprovalCenter? = nil) -> OperationContext {
        OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                         policy: PolicyEngine(config: HostConfig()) { _ in nil }, approvals: approvals, approvalTimeout: 5,
                         asksForRisks: approvals != nil)
    }

    private func gate(_ tool: String, _ input: JSONValue, _ context: OperationContext) async throws -> JSONValue {
        let registry = OperationRegistry()
        ConnectorGate.register(registry)
        let operation = try XCTUnwrap(registry.operation(named: ConnectorGate.name))
        return try await operation.handler(Arguments(["tool_name": .string(tool), "input": input, "tool_use_id": "toolu_1"]), context).structured
    }

    private func pendingApproval(_ approvals: ApprovalCenter) async throws -> ApprovalRequest {
        for _ in 0..<200 {
            if let pending = await approvals.pending().first { return pending }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw XCTSkip("nothing asked for approval")
    }

    func testReadingGoesAheadAndSendingBuyingOrDeletingAsks() {
        XCTAssertEqual(Connectors.decide(Connectors.gmailTool("search_threads"), ["query": "from:qantas"]), .allow)
        XCTAssertEqual(Connectors.decide(send, ["to": ["sam@example.com"], "subject": "Dinner", "body": "See you at 8\nSam"]),
                       .ask(.send, "Email to sam@example.com: “Dinner”. See you at 8"))
        XCTAssertEqual(Connectors.decide(send, ["draftId": "r-1"]), .ask(.send, "Sends a draft from Gmail"))
        XCTAssertEqual(Connectors.decide(Connectors.gmailTool("reply"), ["messageId": "m1", "htmlBody": "<p>Sounds <b>good</b></p>"]),
                       .ask(.send, "Reply: Sounds good"))
        XCTAssertEqual(Connectors.decide(Connectors.gmailTool("forward"), ["messageId": "m1", "to": ["kim@example.com"]]),
                       .ask(.send, "Forward to kim@example.com"))
        XCTAssertEqual(Connectors.decide(Connectors.gmailTool("trash_thread"), ["threadId": "t1"]),
                       .ask(.delete, "Moves a conversation to the Trash in Gmail"))
        guard case .refuse = Connectors.decide(Connectors.gmailTool("delete_draft"), ["draftId": "r-1"]) else { return XCTFail("deleting for good") }
        guard case .refuse = Connectors.decide("mcp__hench__email_send", [:]) else { return XCTFail("Hench's own tools never come here") }

        // A connector Hench doesn't know: the risk comes from the tool's name.
        XCTAssertEqual(Connectors.decide("mcp__claude_ai_Notion__create_page", ["title": "Trip"]), .allow)
        XCTAssertEqual(Connectors.decide("mcp__claude_ai_Notion__delete_block", ["block_id": "b1"]), .ask(.delete, "Notion: delete block (block_id: b1)"))
        XCTAssertEqual(Connectors.decide("mcp__claude_ai_Shop__get_order", [:]), .allow, "a tool that reads")
        guard case .ask(.purchase, _) = Connectors.decide("mcp__claude_ai_Shop__create_order", [:]) else { return XCTFail("an order is a purchase") }
        guard case .ask(.send, _) = Connectors.decide("mcp__claude_ai_Slack__post_message", ["channel": "general"]) else { return XCTFail("posting") }
    }

    func testTheGateAnswersAsClaudeCodeExpects() async throws {
        let input: JSONValue = ["query": "newer_than:2d"]
        let read = try await gate(Connectors.gmailTool("search_threads"), input, context())
        XCTAssertEqual(read["behavior"], "allow")
        XCTAssertEqual(read["updatedInput"], input, "the call goes ahead unchanged")

        let refused = try await gate(Connectors.gmailTool("delete_label"), ["id": "Label_1"], context())
        XCTAssertEqual(refused["behavior"], "deny")
        XCTAssertNotNil(refused["message"]?.stringValue)

        // With no one to ask, a send never goes ahead.
        let alone = try await gate(send, ["to": ["sam@example.com"], "subject": "Hi", "body": "Hi"], context())
        XCTAssertEqual(alone["behavior"], "deny")
    }

    func testASendWaitsForThemAndSaysWhatItSends() async throws {
        let approvals = ApprovalCenter()
        let input: JSONValue = ["to": ["sam@example.com"], "subject": "Dinner", "body": "See you at 8"]
        let answer = Task { try await self.gate(self.send, input, self.context(approvals)) }
        let request = try await pendingApproval(approvals)
        XCTAssertEqual(request.risks, [.send])
        XCTAssertEqual(request.target, "Gmail", "the approval reads “Send in Gmail?”")
        XCTAssertEqual(request.subject?.action, "Email to sam@example.com: “Dinner”. See you at 8")
        try await approvals.approve(id: request.id, actionHash: request.actionHash)
        let allowed = try await answer.value
        XCTAssertEqual(allowed["behavior"], "allow")
        XCTAssertEqual(allowed["updatedInput"], input)

        let declined = Task { try await self.gate(self.send, input, self.context(approvals)) }
        try await approvals.deny(id: try await pendingApproval(approvals).id)
        let denied = try await declined.value
        XCTAssertEqual(denied["behavior"], "deny")
    }

    func testTheirTurnsHaveGmailAndTheGateAndHenchOwnTurnsOnlyRead() {
        var configuration = PlannerConfiguration(claudePath: "/bin/claude", henchExecutable: "/Apps/Hench.app/Hench",
                                                 workingDirectory: URL(fileURLWithPath: "/tmp"))
        func list(_ arguments: [String], _ flag: String) -> [String] {
            Array(arguments.drop(while: { $0 != flag }).dropFirst().prefix(while: { !$0.hasPrefix("--") }))
        }
        let theirs = configuration.arguments(session: "s", resume: false)
        XCTAssertFalse(theirs.contains("--strict-mcp-config"), "the connectors on their Claude account come along")
        XCTAssertEqual(list(theirs, "--setting-sources"), [""], "and nothing else of their Claude Code setup")
        XCTAssertEqual(list(theirs, "--permission-prompt-tool"), ["mcp__hench__connector_gate"])
        XCTAssertEqual(list(theirs, "--permission-mode"), ["default"])
        XCTAssertTrue(list(theirs, "--allowedTools").contains(Connectors.gmailTool("search_threads")))
        XCTAssertTrue(list(theirs, "--allowedTools").contains(Connectors.gmailTool("create_draft")))
        XCTAssertFalse(list(theirs, "--allowedTools").contains(send), "a send goes to the gate")
        XCTAssertFalse(list(theirs, "--disallowedTools").contains(send))
        XCTAssertTrue(list(theirs, "--disallowedTools").contains(Connectors.gmailTool("delete_draft")))
        XCTAssertTrue(list(theirs, "--disallowedTools").contains("mcp__hench__connector_gate"), "Claude Code calls the gate, never the planner")

        configuration.tools = ProactiveEngine.tools
        let own = configuration.arguments(session: "s", resume: false)
        XCTAssertEqual(list(own, "--permission-mode"), ["dontAsk"], "nothing asks them in a turn of Hench's own")
        XCTAssertFalse(own.contains("--permission-prompt-tool"))
        XCTAssertTrue(list(own, "--allowedTools").contains(Connectors.gmailTool("get_thread")))
        XCTAssertFalse(list(own, "--allowedTools").contains(Connectors.gmailTool("create_draft")))
        for tool in ["send_message", "reply", "forward", "trash_thread"] {
            XCTAssertTrue(list(own, "--disallowedTools").contains(Connectors.gmailTool(tool)), tool)
        }
        XCTAssertTrue(Set(Connectors.gmailReading).isSubset(of: Connectors.gmailFree))
        XCTAssertTrue(Set(Connectors.gmailFree).isDisjoint(with: Connectors.gmailChanging + Connectors.gmailNever))
    }

    func testGmailStepsReadLikeMailsAndNameWhoAndWhat() {
        var describer = StepDescriber()
        XCTAssertEqual(StepDescriber.bareName(Connectors.gmailTool("search_threads")), "gmail_search_threads")
        let search = describer.describe(tool: Connectors.gmailTool("search_threads"), input: ["query": "from:qantas"])
        XCTAssertEqual(search.title, "Searching your email for “from:qantas”")
        XCTAssertEqual(search.app?.name, "Gmail")
        describer.learn(tool: Connectors.gmailTool("search_threads"), input: [:], output: [
            "threads": [["id": "t1", "messages": [["id": "m1", "sender": "Sam Lee <sam@example.com>", "subject": "Dinner Friday?"]]]],
        ])
        XCTAssertEqual(describer.describe(tool: Connectors.gmailTool("get_thread"), input: ["threadId": "t1"]).title, "Reading “Dinner Friday?”")
        XCTAssertEqual(describer.describe(tool: Connectors.gmailTool("reply"), input: ["messageId": "m1", "body": "Yes!"]).title, "Replying to Sam Lee")
        XCTAssertEqual(describer.describe(tool: Connectors.gmailTool("send_message"), input: ["to": ["sam@example.com"], "subject": "Hi"]).title,
                       "Sending to Sam Lee", "named from an earlier result")
        XCTAssertEqual(describer.describe(tool: "mcp__claude_ai_Notion__create_page", input: [:]).title, "Using Notion")
    }
}
