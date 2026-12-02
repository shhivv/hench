import Foundation
import HostKit
import XCTest
@testable import MCP

/// arc-cua's request semantics: one at a time, in order; `ping` and cancellation never wait.
final class ConcurrencyTests: XCTestCase {
    private func slow(_ peer: RawPeer, _ id: JSONValue, tag: String) async throws {
        try await peer.request(id, "tools/call", ["name": "slow", "arguments": ["tag": .string(tag)]])
    }

    func testPingIsAnsweredWhileASlowToolRuns() async throws {
        let fixture = Fixture()
        try await slow(fixture.peer, 1, tag: "a")
        try await fixture.recorder.wait(for: "a:start")
        try await fixture.peer.request(2, "ping")
        let ping = try await fixture.peer.result(2)
        XCTAssertEqual(ping, [:])
        let slowAnswered = await fixture.peer.hasReply(1)
        XCTAssertFalse(slowAnswered, "the slow call is still running")
        await fixture.gate.release()
        let done = try await fixture.peer.result(1)
        XCTAssertEqual(done["structuredContent"], ["tag": "a"])
    }

    func testRequestsRunOneAtATimeInOrder() async throws {
        let fixture = Fixture()
        try await slow(fixture.peer, 1, tag: "a")
        try await slow(fixture.peer, 2, tag: "b")
        try await fixture.recorder.wait(for: "a:start")
        try await Task.sleep(nanoseconds: 50_000_000)
        let early = await fixture.recorder.events
        XCTAssertEqual(early, ["a:start"], "b waits for a")
        await fixture.gate.release()
        _ = try await fixture.peer.result(2)
        let events = await fixture.recorder.events
        XCTAssertEqual(events, ["a:start", "a:end", "b:start", "b:end"])
        let order = await fixture.peer.inbox.messages.compactMap { $0["id"] }
        XCTAssertEqual(order, [1, 2])
    }

    func testCancellingAQueuedRequestSkipsItSilently() async throws {
        let fixture = Fixture()
        try await slow(fixture.peer, 1, tag: "a")
        try await slow(fixture.peer, 2, tag: "b")
        try await fixture.recorder.wait(for: "a:start")
        try await fixture.peer.cancel(2)
        try await Task.sleep(nanoseconds: 20_000_000)
        await fixture.gate.release()
        _ = try await fixture.peer.result(1)
        try await fixture.peer.request(3, "tools/call", ["name": "echo", "arguments": ["text": "after"]])
        _ = try await fixture.peer.result(3)
        let events = await fixture.recorder.events
        XCTAssertFalse(events.contains("b:start"), "a cancelled queued request is never performed")
        let answered = await fixture.peer.hasReply(2)
        XCTAssertFalse(answered, "and never answered")
    }

    func testCancellingARunningRequestStopsItWithoutAReply() async throws {
        let fixture = Fixture()
        try await slow(fixture.peer, "r", tag: "a")
        try await fixture.recorder.wait(for: "a:start")
        try await fixture.peer.cancel("r")
        try await fixture.recorder.wait(for: "a:cancelled:true")
        try await Task.sleep(nanoseconds: 50_000_000)
        try await fixture.peer.request(2, "ping")
        _ = try await fixture.peer.result(2)
        let answered = await fixture.peer.hasReply("r")
        XCTAssertFalse(answered, "a cancelled request gets no reply")
        // The queue moves on.
        await fixture.gate.release()
        try await slow(fixture.peer, 3, tag: "next")
        _ = try await fixture.peer.result(3)
    }

    func testCancellingSomethingUnknownOrFinishedIsIgnored() async throws {
        let fixture = Fixture()
        try await fixture.peer.request(1, "ping")
        _ = try await fixture.peer.result(1)
        try await fixture.peer.cancel(1)
        try await fixture.peer.cancel("never-sent")
        try await fixture.peer.request(2, "ping")
        _ = try await fixture.peer.result(2)
        let messages = await fixture.peer.inbox.messages
        XCTAssertEqual(messages.count, 2)
    }

    func testReadOnlyToolsMayRunConcurrently() async throws {
        let fixture = Fixture()
        try await slow(fixture.peer, 1, tag: "a")
        try await fixture.recorder.wait(for: "a:start")
        try await fixture.peer.request(2, "tools/call", ["name": "peek"])
        let peeked = try await fixture.peer.result(2, timeout: 2)
        XCTAssertEqual(peeked["structuredContent"], ["peeked": true])

        // A tool that asks to be concurrent but is not read-only waits its turn.
        try await fixture.peer.request(3, "tools/call", ["name": "pushy"])
        try await Task.sleep(nanoseconds: 50_000_000)
        let early = await fixture.recorder.events
        XCTAssertFalse(early.contains("pushy"))
        await fixture.gate.release()
        _ = try await fixture.peer.result(3)
        let events = await fixture.recorder.events
        XCTAssertEqual(events, ["a:start", "peek", "a:end", "pushy"])
    }

    func testSerialToolsTakeTurnsAcrossConnections() async throws {
        let fixture = Fixture()
        let other = fixture.connect()
        try await slow(fixture.peer, 1, tag: "a")
        try await fixture.recorder.wait(for: "a:start")
        try await slow(other, 1, tag: "b")
        try await Task.sleep(nanoseconds: 50_000_000)
        let early = await fixture.recorder.events
        XCTAssertEqual(early, ["a:start"], "the second connection waits for the Mac")
        await fixture.gate.release()
        _ = try await other.result(1)
        let events = await fixture.recorder.events
        XCTAssertEqual(events, ["a:start", "a:end", "b:start", "b:end"])
    }

    func testSessionScopeLetsConnectionsRunSideBySide() async throws {
        let fixture = Fixture { $0.serialScope = .session }
        let other = fixture.connect()
        try await slow(fixture.peer, 1, tag: "a")
        try await slow(other, 1, tag: "b")
        try await fixture.recorder.wait(for: "a:start")
        try await fixture.recorder.wait(for: "b:start")
        await fixture.gate.release()
        _ = try await fixture.peer.result(1)
        _ = try await other.result(1)
    }

    func testRequestsAlreadyReadStillRunAfterInputEnds() async throws {
        let fixture = Fixture()
        try await slow(fixture.peer, 1, tag: "a")
        try await fixture.recorder.wait(for: "a:start")
        fixture.peer.transport.closeWrite()
        await fixture.gate.release()
        let result = try await fixture.peer.result(1)
        XCTAssertEqual(result["structuredContent"], ["tag": "a"])
        await fixture.serving.value
    }
}
