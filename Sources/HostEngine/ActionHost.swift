import Foundation
import HostKit
import MacSystem

/// The action host: settings, policy, the operation registry, tasks, approvals, audit, traces and the kill
/// switch, assembled once per process. The app and `hench-sdk` create one, register the Mac
/// operations into it, and serve it over MCP.
public final class ActionHost: @unchecked Sendable {
    public struct Options: Sendable {
        /// Where ledgers, task records, traces, audit logs and settings live. Tests pass a temporary folder.
        public var supportDirectory: URL
        /// Read managed preferences (MDM) and the user settings file. Tests turn it off.
        public var loadSettings: Bool
        /// Watch for the kill-switch hotkey (and user input when configured).
        public var startKillSwitch: Bool
        /// Keep task records on disk.
        public var persistTasks: Bool

        public init(supportDirectory: URL = HostPaths.supportDirectory, loadSettings: Bool = true, startKillSwitch: Bool = true, persistTasks: Bool = true) {
            self.supportDirectory = supportDirectory; self.loadSettings = loadSettings
            self.startKillSwitch = startKillSwitch; self.persistTasks = persistTasks
        }
    }

    public let options: Options
    public let settings: LoadedHostConfig
    public var config: HostConfig { settings.config }
    public let policy: PolicyEngine
    public let operations = OperationRegistry()
    public let approvals: ApprovalCenter
    public let undo = UndoRegistry()
    public let checks: CheckRegistry
    public let audit: AuditLog?
    public let traces: TraceRecorder
    public let killSwitch: KillSwitch
    public let sessions: SessionLedgers
    /// arc-cua's driver: snapshots, parked windows and the apps it reads, shared by every caller.
    public let driver = DesktopDriver()
    public private(set) var tasks: TaskManager!
    /// What `StepExecutor` records as the user's state when a task starts. Set by the Mac layer.
    public var startState: StepExecutor.StartState = { (nil, nil, nil) }
    /// Whether the screen is locked: operations that need it are refused at once while it is.
    public let screen: ScreenLockSource

    /// `screen` is the session's lock (tests pass their own).
    public init(options: Options = Options(), screen: ScreenLockSource = SystemScreenLock.shared) {
        self.options = options
        self.screen = screen
        let root = options.supportDirectory
        if options.loadSettings {
            settings = HostConfigStore(userSettingsURL: root.appendingPathComponent("host-settings.json")).load()
        } else {
            settings = LoadedHostConfig(config: HostConfig(), sources: [:], problems: [])
        }
        settings.config.applyProcessWide()
        policy = PolicyEngine(config: settings.config)
        approvals = ApprovalCenter()
        checks = CheckRegistry()
        let auditDirectory = options.loadSettings ? URL(fileURLWithPath: HostPaths.expand(settings.config.auditLogDirectory))
                                                  : root.appendingPathComponent("audit", isDirectory: true)
        do {
            audit = try AuditLog(directory: auditDirectory, exportCommand: settings.config.auditExportCommand)
        } catch {
            HostLog.logger("engine").fault("Audit log unavailable: \(String(describing: error), privacy: .public)")
            audit = nil
        }
        traces = TraceRecorder(root: root.appendingPathComponent("traces", isDirectory: true), enabled: settings.config.tracesEnabled)
        killSwitch = KillSwitch(config: settings.config)
        sessions = SessionLedgers(root: root.appendingPathComponent("sessions", isDirectory: true))
    }

    /// Build the task manager once operations, checks and undo executors are registered, recover what a crash
    /// left behind, and start the kill switch.
    @discardableResult
    public func start() async -> [String: [CleanupOutcome]] {
        let environment = TaskEnvironment(
            config: config, policy: policy, ledgerRoot: options.supportDirectory.appendingPathComponent("ledgers", isDirectory: true),
            storeRoot: options.persistTasks ? options.supportDirectory.appendingPathComponent("tasks", isDirectory: true) : nil,
            audit: audit, traces: traces, approvals: approvals, undo: undo, checks: checks
        )
        let manager = TaskManager(environment: environment, executor: StepExecutor(registry: operations, startState: { [weak self] in
            self?.startState() ?? (nil, nil, nil)
        }, screen: screen))
        tasks = manager
        let recovered = await manager.recoverUnfinishedLedgers()
        await sessions.recover(undo: undo)
        if options.startKillSwitch {
            await manager.bind(to: killSwitch)
            _ = killSwitch.start()
        }
        return recovered
    }

    /// A context for a direct tool call (outside a task): the session's ledger, approvals out of band.
    /// With `asksForRisks`, a risk not allowed waits up to `approvalTimeout` seconds for a person instead of failing.
    public func context(caller: Caller, session: String, allowedRisks: Set<RiskCategory> = [], asksForRisks: Bool = false,
                        approvalTimeout: TimeInterval = 120, cancelled: @escaping @Sendable () -> Bool = { false }) -> OperationContext {
        OperationContext(caller: caller, scope: "session-\(session)", ledger: sessions.ledger(for: session), allowedRisks: allowedRisks, policy: policy,
                         approvals: approvals, approvalTimeout: approvalTimeout, asksForRisks: asksForRisks, cancelled: cancelled)
    }

    /// What the host can do on this Mac, for `status`.
    public func statusReport() -> JSONValue {
        [
            "macos": .string(MacOS.versionString),
            "permissions": PermissionsReport.current().json,
            "private_apis": .object(PrivateAPI.report().mapValues(JSONValue.bool)),
            "private_apis_enabled": .bool(PrivateAPI.enabled),
            "operations": .number(Double(operations.names.count)),
            "kill_switch": killSwitch.status,
            "settings": settings.json,
        ]
    }
}

/// Ledgers for direct tool calls, one per MCP session, so what a planner opened outside a task can still be
/// put back (`session_cleanup`), and parked windows are released after a crash.
public final class SessionLedgers: @unchecked Sendable {
    private let root: URL
    private let lock = NSLock()
    private var ledgers: [String: Ledger] = [:]

    public init(root: URL) { self.root = root }

    /// The session's ledger, created on first use. Falls back to an in-memory recorder if the disk refuses.
    public func ledger(for session: String) -> LedgerRecorder {
        lock.withLock {
            if let ledger = ledgers[session] { return ledger }
            guard let ledger = try? Ledger.begin(taskID: "session-\(session)", root: root) else { return NoLedger() }
            ledgers[session] = ledger
            return ledger
        }
    }

    public func existing(_ session: String) -> Ledger? { lock.withLock { ledgers[session] } }

    /// Undo the session's changes and forget it.
    public func cleanup(_ session: String, mode: CleanupMode, undo: UndoRegistry) async -> [CleanupOutcome] {
        guard let ledger = existing(session) else { return [] }
        let outcomes = await ledger.runCleanup(mode: mode, registry: undo)
        lock.withLock { ledgers[session] = nil }
        return outcomes
    }

    /// After a crash, put back what sessions left temporary (parked windows, borrowed focus and clipboard),
    /// without quitting apps a planner opened for the user.
    func recover(undo: UndoRegistry) async {
        for ledger in Ledger.unfinished(root: root) {
            _ = await ledger.runCleanup(mode: .keep, registry: undo)
        }
    }
}

/// The host's version, as `status` and the MCP server report it.
public enum HostVersion {
    public static let current = "0.3.0"
}
