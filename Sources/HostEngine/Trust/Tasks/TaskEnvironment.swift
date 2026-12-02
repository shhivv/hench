import Foundation
import HostKit

/// The services a task manager runs tasks with. Tests pass temporary roots; the app passes the defaults.
public struct TaskEnvironment: Sendable {
    public var config: HostConfig
    public var policy: PolicyEngine
    public var ledgerRoot: URL
    /// Where task records persist; nil keeps them in memory only.
    public var storeRoot: URL?
    public var audit: AuditLog?
    public var traces: TraceRecorder
    public var approvals: ApprovalCenter
    public var undo: UndoRegistry
    public var checks: CheckRegistry
    public var resolver: StepResolver
    /// How long finished task records are kept.
    public var recordTTL: TimeInterval
    /// How long one undo may take during cleanup.
    public var cleanupEntryTimeout: TimeInterval
    /// Tasks that may wait in QUEUED before `create` refuses with `busy`.
    public var maxQueued: Int

    public init(
        config: HostConfig = HostConfig(), policy: PolicyEngine? = nil, ledgerRoot: URL = Ledger.defaultRoot,
        storeRoot: URL? = HostPaths.tasks, audit: AuditLog? = nil, traces: TraceRecorder? = nil,
        approvals: ApprovalCenter = ApprovalCenter(), undo: UndoRegistry = UndoRegistry(), checks: CheckRegistry = CheckRegistry(),
        resolver: StepResolver = StepResolver(), recordTTL: TimeInterval = 24 * 60 * 60, cleanupEntryTimeout: TimeInterval = 20,
        maxQueued: Int = 100
    ) {
        self.config = config
        self.policy = policy ?? PolicyEngine(config: config)
        self.ledgerRoot = ledgerRoot
        self.storeRoot = storeRoot
        self.audit = audit
        self.traces = traces ?? TraceRecorder(enabled: config.tracesEnabled)
        self.approvals = approvals
        self.undo = undo
        self.checks = checks
        self.resolver = resolver
        self.recordTTL = recordTTL
        self.cleanupEntryTimeout = cleanupEntryTimeout
        self.maxQueued = maxQueued
    }
}
