import Foundation

/// Every failure the host reports to a caller. `code` is stable and machine-readable;
/// tools return it as `structuredContent.code`, as arc-cua does.
public struct HostError: Error, Codable, Hashable, Sendable, CustomStringConvertible {
    public struct Code: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(stringLiteral value: String) { self.rawValue = value }

        // arc-cua's codes, kept so its benchmark harness reads ours.
        public static let invalidArguments: Code = "invalid_arguments"
        public static let permissionDenied: Code = "permission_denied"
        public static let snapshotExpired: Code = "snapshot_expired"
        public static let unknownTool: Code = "unknown_tool"
        public static let internalError: Code = "internal_error"
        public static let targetUnavailable: Code = "target_unavailable"
        public static let unsupportedAction: Code = "unsupported_action"
        public static let staleState: Code = "stale_state"
        // The host's own.
        public static let notFound: Code = "not_found"
        public static let appNotRunning: Code = "app_not_running"
        public static let windowNotFound: Code = "window_not_found"
        public static let elementNotFound: Code = "element_not_found"
        public static let timeout: Code = "timeout"
        public static let cancelled: Code = "cancelled"
        public static let privateAPIUnavailable: Code = "private_api_unavailable"
        public static let consentRequired: Code = "consent_required"
        public static let policyDenied: Code = "policy_denied"
        public static let needsApproval: Code = "needs_approval"
        public static let riskNotAllowed: Code = "risk_not_allowed"
        public static let protectedTarget: Code = "protected_target"
        public static let killed: Code = "killed"
        public static let scriptError: Code = "script_error"
        public static let commandFailed: Code = "command_failed"
        /// The operation needs the screen (windows, pixels or input) and it is locked.
        public static let screenLocked: Code = "screen_locked"
    }

    public var code: Code
    public var message: String
    public var details: [String: JSONValue]?

    public init(_ code: Code, _ message: String, details: [String: JSONValue]? = nil) {
        self.code = code
        self.message = message
        self.details = details
    }

    public var description: String { "\(code.rawValue): \(message)" }

    public static func invalidArguments(_ message: String) -> HostError { HostError(.invalidArguments, message) }
    public static func notFound(_ message: String) -> HostError { HostError(.notFound, message) }
    public static func unsupported(_ message: String) -> HostError { HostError(.unsupportedAction, message) }
    public static func permission(_ message: String) -> HostError { HostError(.permissionDenied, message) }
    public static func internalError(_ message: String) -> HostError { HostError(.internalError, message) }

    /// Any error as a `HostError`; foreign errors become `internal_error`.
    public static func from(_ error: Error) -> HostError {
        if let error = error as? HostError { return error }
        if error is CancellationError { return HostError(.cancelled, "Cancelled") }
        return HostError(.internalError, String(describing: error))
    }
}
