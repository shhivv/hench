import Foundation
import HostKit
import Security
import XCTest
@testable import MCP

/// The test runner is the peer in all of these: it connects to its own socket.
final class PeerAuthTests: XCTestCase {
    private var socket = TemporarySocket()

    override func setUp() { socket = TemporarySocket() }
    override func tearDown() { socket.cleanUp() }

    func testKernelReportsOurUIDPIDAndAuditToken() async throws {
        let peer = try await ownPeerInfo()
        XCTAssertEqual(peer.pid, getpid())
        XCTAssertEqual(peer.uid, geteuid())
        XCTAssertEqual(peer.auditToken.count, MemoryLayout<audit_token_t>.size)
        XCTAssertNil(PeerAuthenticator.refusal(of: peer, policy: .sameUser))
    }

    func testAnotherUserIsRefused() async throws {
        let peer = try await ownPeerInfo()
        let refusal = PeerAuthenticator.refusal(of: peer, policy: PeerPolicy(uid: geteuid() &+ 1))
        XCTAssertEqual(refusal, "uid \(geteuid()) is not \(geteuid() &+ 1)")
    }

    func testRefusedPeersAreDroppedBeforeAnyProtocol() async throws {
        let admitted = Locked(false)
        let server = UnixSocketServer(path: socket.path, policy: PeerPolicy(uid: geteuid() &+ 1)) { transport, _ in
            admitted.withLock { $0 = true }
            transport.close()
        }
        try server.start()
        defer { server.stop() }
        let client = try UnixSocketClient.connect(path: socket.path)
        let ended = await inputEnds(client, within: 2)
        XCTAssertTrue(ended, "the server hangs up")
        XCTAssertFalse(admitted.current)
    }

    func testRequirementOfAnotherTeamIsRefused() async throws {
        let peer = try await ownPeerInfo()
        let refusal = PeerAuthenticator.refusal(of: peer, policy: PeerPolicy(codeRequirement: CodeSigning.teamRequirement("ZZZZZZZZZZ")))
        XCTAssertNotNil(refusal)
        XCTAssertTrue(refusal?.hasPrefix("SecCodeCheckValidity") == true, refusal ?? "")

        // End to end: the connection is dropped.
        let admitted = Locked(false)
        let server = UnixSocketServer(path: socket.path, policy: PeerPolicy(codeRequirement: CodeSigning.teamRequirement("ZZZZZZZZZZ"))) { transport, _ in
            admitted.withLock { $0 = true }
            transport.close()
        }
        try server.start()
        defer { server.stop() }
        let client = try UnixSocketClient.connect(path: socket.path)
        let ended = await inputEnds(client, within: 5)
        XCTAssertTrue(ended)
        XCTAssertFalse(admitted.current)
    }

    func testUnparsableRequirementFailsClosed() async throws {
        let peer = try await ownPeerInfo()
        let refusal = PeerAuthenticator.refusal(of: peer, policy: PeerPolicy(codeRequirement: "this is not a requirement ((("))
        XCTAssertTrue(refusal?.hasPrefix("SecRequirementCreateWithString") == true, refusal ?? "nil")
    }

    /// The peer check must agree with what this process satisfies when it checks itself, for Apple anchors and
    /// for the runner's own signing identifier. The identifier holds even for an ad-hoc signed runner (Xcode's
    /// `xctest` here), so it shows a satisfied requirement being accepted end to end.
    func testPeerCheckAgreesWithSelfCheck() async throws {
        let peer = try await ownPeerInfo()
        var candidates = ["anchor apple", "anchor apple generic", CodeSigning.teamRequirement("ZZZZZZZZZZ")]
        if let identifier = Self.signingIdentifier() { candidates.append("identifier \"\(identifier)\"") }
        var satisfied: [String] = []
        for requirement in candidates {
            let selfSatisfies = (try? CodeSigning.checkSelf(requirement: requirement)) != nil
            let peerRefusal = PeerAuthenticator.refusal(of: peer, policy: PeerPolicy(codeRequirement: requirement))
            XCTAssertEqual(peerRefusal == nil, selfSatisfies, "\(requirement): \(peerRefusal ?? "accepted")")
            if selfSatisfies { satisfied.append(requirement) }
        }
        guard let requirement = satisfied.last else { throw XCTSkip("The test runner satisfies none of \(candidates)") }

        // End to end: a peer that satisfies the requirement is served.
        let server = MCPServer(configuration: .init(name: "h", version: "1"))
        let listener = try server.listen(on: socket.path, policy: PeerPolicy(codeRequirement: requirement))
        defer { listener.stop() }
        let client = try MCPClient.connect(socketPath: socket.path)
        try await client.ping(timeout: 5)
        await client.close()
    }

    /// This process's signing identifier, such as `com.apple.xctest`.
    private static func signingIdentifier() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(), &information) == errSecSuccess
        else { return nil }
        return (information as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String
    }

    func testSameTeamFollowsThisProcessesSignature() {
        let policy = PeerPolicy.sameTeam()
        XCTAssertEqual(policy.uid, geteuid())
        if let team = CodeSigning.teamIdentifier() {
            XCTAssertEqual(policy.codeRequirement, #"anchor apple generic and certificate leaf[subject.OU] = "\#(team)""#)
        } else {
            XCTAssertNil(policy.codeRequirement, "no team: user check only")
        }
    }
}
