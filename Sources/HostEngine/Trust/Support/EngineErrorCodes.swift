import HostKit

/// Error codes the trust core adds to HostKit's. Stable: callers match on them.
public extension HostError.Code {
    /// An approval was presented for a different action than the one it was issued for.
    static let approvalMismatch: Self = "approval_mismatch"
    /// The approval expired before anyone decided.
    static let approvalExpired: Self = "approval_expired"
    /// A task status change the state machine does not allow.
    static let illegalTransition: Self = "illegal_transition"
    /// The task used up `max_actions`.
    static let actionLimit: Self = "max_actions_reached"
    /// A check kind nobody registered.
    static let unknownCheck: Self = "unknown_check"
    /// Cleanup found no executor for an undo.
    static let noUndoExecutor: Self = "no_undo_executor"
    /// An administrator forced this setting through managed preferences.
    static let configLocked: Self = "config_locked"
    /// A secret input could not be read (Keychain item missing or locked).
    static let secretUnavailable: Self = "secret_unavailable"
    /// The task's verification checks did not all pass.
    static let checkFailed: Self = "check_failed"
    /// Too many tasks are waiting to run.
    static let busy: Self = "busy"
}
