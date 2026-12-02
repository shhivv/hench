import Darwin
import Foundation
import Security

/// The process on the other end of a Unix socket, as the kernel reports it.
public struct PeerInfo: Hashable, Sendable {
    /// The peer's process id when it connected (`LOCAL_PEERPID`); for logs, as pids are reused.
    public let pid: pid_t
    /// The peer's effective user id (`LOCAL_PEERCRED`).
    public let uid: uid_t
    /// The peer's primary group id.
    public let gid: gid_t
    /// The peer's audit token (`audit_token_t`, 32 bytes): names the exact process even if its pid is reused.
    public let auditToken: Data

    public init(pid: pid_t, uid: uid_t, gid: gid_t, auditToken: Data) {
        self.pid = pid
        self.uid = uid
        self.gid = gid
        self.auditToken = auditToken
    }
}

/// Who may connect: always one user, and optionally only code that satisfies a code-signing requirement.
public struct PeerPolicy: Sendable {
    /// The only user id allowed to connect.
    public var uid: uid_t
    /// A requirement in Apple's code-signing language, such as
    /// `anchor apple generic and certificate leaf[subject.OU] = "TEAMID"`; nil checks the user only.
    public var codeRequirement: String?

    public init(uid: uid_t = geteuid(), codeRequirement: String? = nil) {
        self.uid = uid
        self.codeRequirement = codeRequirement
    }

    /// This user, any code.
    public static var sameUser: PeerPolicy { PeerPolicy() }

    /// This user, and only code signed by this process's own team. When this process has no team (ad-hoc or
    /// unsigned), falls back to the user check and logs that it did.
    public static func sameTeam() -> PeerPolicy {
        guard let team = CodeSigning.teamIdentifier() else {
            log.error("This process has no signing team; peers are checked by user only")
            return .sameUser
        }
        return PeerPolicy(codeRequirement: CodeSigning.teamRequirement(team))
    }
}

/// Reads and judges a socket peer.
public enum PeerAuthenticator {
    /// The peer's credentials: uid from `LOCAL_PEERCRED`, pid from `LOCAL_PEERPID`, audit token from `LOCAL_PEERTOKEN`.
    public static func peer(of fd: Int32) throws -> PeerInfo {
        var credentials = xucred()
        var length = socklen_t(MemoryLayout<xucred>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, &credentials, &length) == 0 else { throw TransportError.lastError("LOCAL_PEERCRED") }
        guard credentials.cr_version == XUCRED_VERSION else { throw TransportError.system(call: "LOCAL_PEERCRED", errno: EPROTO) }

        var pid: pid_t = 0
        length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0 else { throw TransportError.lastError("LOCAL_PEERPID") }

        var token = audit_token_t()
        length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 else { throw TransportError.lastError("LOCAL_PEERTOKEN") }

        return PeerInfo(pid: pid, uid: credentials.cr_uid, gid: credentials.cr_groups.0, auditToken: withUnsafeBytes(of: &token) { Data($0) })
    }

    /// Why the policy refuses the peer; nil when it is allowed.
    public static func refusal(of peer: PeerInfo, policy: PeerPolicy) -> String? {
        guard peer.uid == policy.uid else { return "uid \(peer.uid) is not \(policy.uid)" }
        guard let requirement = policy.codeRequirement else { return nil }
        do {
            try CodeSigning.check(auditToken: peer.auditToken, requirement: requirement)
            return nil
        } catch {
            return "\(error)"
        }
    }
}

/// Code-signing checks through Security.framework.
public enum CodeSigning {
    /// A failed check: which step failed and the Security status.
    public struct Failure: Error, CustomStringConvertible {
        /// The Security call that failed.
        public let step: String
        /// What it returned.
        public let status: OSStatus

        public var description: String {
            let text = SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "OSStatus \(status)"
            return "\(step): \(text)"
        }
    }

    /// The requirement for code signed by an Apple-issued certificate (Developer ID or Apple Development) of one team.
    public static func teamRequirement(_ team: String) -> String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// Checks the running process an audit token names against a requirement. An unparsable requirement fails.
    public static func check(auditToken: Data, requirement: String) throws {
        let attributes = [kSecGuestAttributeAudit as String: auditToken] as CFDictionary
        var code: SecCode?
        let status = SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code)
        guard status == errSecSuccess, let code else { throw Failure(step: "SecCodeCopyGuestWithAttributes", status: status) }
        try check(code, requirement: requirement)
    }

    /// Checks this process against a requirement, to compare a peer check with what the process itself satisfies.
    public static func checkSelf(requirement: String) throws {
        var code: SecCode?
        let status = SecCodeCopySelf(SecCSFlags(), &code)
        guard status == errSecSuccess, let code else { throw Failure(step: "SecCodeCopySelf", status: status) }
        try check(code, requirement: requirement)
    }

    /// This process's signing team, or nil when it is ad-hoc signed or unsigned.
    public static func teamIdentifier() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess
        else { return nil }
        return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private static func check(_ code: SecCode, requirement text: String) throws {
        var requirement: SecRequirement?
        var status = SecRequirementCreateWithString(text as CFString, SecCSFlags(), &requirement)
        guard status == errSecSuccess, let requirement else { throw Failure(step: "SecRequirementCreateWithString", status: status) }
        status = SecCodeCheckValidity(code, SecCSFlags(), requirement)
        guard status == errSecSuccess else { throw Failure(step: "SecCodeCheckValidity", status: status) }
    }
}
