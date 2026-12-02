import AppKit
import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// How much one observation may read.
public struct ReadLimits: Hashable, Sendable {
    /// The most elements, and the deepest nesting, one observation keeps (arc-cua's limits).
    public var maxElements: Int
    /// The deepest nesting one observation walks.
    public var maxDepth: Int
    /// The most seconds one observation spends reading; past it the snapshot is partial.
    public var budget: Double

    /// arc-cua's limits, and a 10 s budget.
    public init(maxElements: Int = 1200, maxDepth: Int = 18, budget: Double = 10) {
        self.maxElements = maxElements; self.maxDepth = maxDepth; self.budget = budget
    }
}

/// One app, by process id, read and controlled through accessibility (tier 2 of the channel ladder).
///
/// All of the app's accessibility traffic goes through one serial queue, and every message gives up after the
/// messaging timeout, so one hung app cannot stall another, or the host. Its notifications are observed on a
/// run loop thread of its own. Element ids are numbered per window and stay stable for an element's lifetime.
public final class AXApp: @unchecked Sendable {
    /// The app's process.
    public let pid: pid_t
    /// The app's name as the Dock shows it.
    public let name: String
    /// The app's bundle id, if it has one.
    public let bundleID: String?
    /// Seconds before a message to the app gives up.
    public let messagingTimeout: Double
    /// The read path observations use.
    public let readPreference: ReadPreference
    /// How much one observation may read.
    public let limits: ReadLimits

    let queue: DispatchQueue
    let element: AXElement
    let hub: NotificationHub
    let log = HostLog.logger("ax")
    /// The private whole-subtree read, when this Mac has it and the read preference allows it.
    let hierarchyAPI: HierarchyAPI?
    let isChromium: Bool
    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()

    // Touched only on `queue`.
    var windowStates: [UInt32: WindowState] = [:]
    var enabledSwitches: Set<String> = []
    private var released = false

    /// Start working with a running app. Fails with `target_unavailable` when no such app runs and
    /// `permission_denied` without Accessibility. The messaging timeout is kept within 0.25–1 s.
    public init(pid: pid_t, messagingTimeout: Double = 0.5, readPreference: ReadPreference = .automatic, limits: ReadLimits = ReadLimits()) throws {
        guard AXIsProcessTrusted() else { throw HostError.permission("Accessibility is not granted to the host") }
        guard let app = RunningApps.app(pid), !app.isTerminated else {
            throw HostError(.targetUnavailable, "No app is running with process ID \(pid).")
        }
        self.pid = pid
        self.name = app.localizedName ?? "process \(pid)"
        self.bundleID = app.bundleIdentifier
        self.messagingTimeout = min(1, max(0.25, messagingTimeout))
        self.readPreference = readPreference
        self.limits = limits
        self.queue = DispatchQueue(label: "thirdhand.ax.\(pid)", qos: .userInitiated)
        self.element = AXElement.application(pid)
        self.element.setMessagingTimeout(Float(self.messagingTimeout))
        self.hierarchyAPI = readPreference == .batched ? nil : try? HierarchyAPI.load()
        self.isChromium = RunningApps.isChromium(pid)
        // Journal first, so nothing that happens during the first observation is missed.
        self.hub = NotificationHub(pid: pid)
        queue.setSpecific(key: Self.queueKey, value: ObjectIdentifier(self))
        hub.start()
    }

    deinit { hub.stop() }

    var timeout: Float { Float(messagingTimeout) }

    /// An element-valued attribute, ready to be messaged within the app's timeout.
    func timedElement(_ value: CFTypeRef?) -> AXElement? { AXCF.element(value)?.timed(timeout) }

    /// An array-valued attribute's elements, each ready to be messaged within the app's timeout.
    func timedElements(_ value: CFTypeRef?) -> [AXElement] { AXCF.elements(value).map { $0.timed(timeout) } }

    /// Run on the app's queue; inline when already on it (an input deliverer calling back), which would
    /// otherwise deadlock.
    func sync<T>(_ work: () throws -> T) throws -> T {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(self) { return try checked(work) }
        return try queue.sync { try checked(work) }
    }

    private func checked<T>(_ work: () throws -> T) throws -> T {
        guard !released else { throw HostError(.targetUnavailable, "\(name) was released; start working with it again") }
        return try work()
    }

    /// Stop observing the app; its snapshots can no longer be acted on.
    public func release() {
        let release = { [self] in
            released = true
            windowStates.removeAll()
        }
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(self) { release() } else { queue.sync(execute: release) }
        hub.stop()
    }

    /// Whether the process still runs.
    public var isRunning: Bool { kill(pid, 0) == 0 || errno == EPERM }

    func checkRunning() throws {
        guard isRunning else { throw HostError(.targetUnavailable, "\(name) (process ID \(pid)) quit.") }
    }

    func state(for window: UInt32) -> WindowState {
        if let state = windowStates[window] { return state }
        let state = WindowState()
        windowStates[window] = state
        return state
    }

    /// The app's accessibility notification count, for settling; nil when they cannot be watched.
    public func settleProbe() -> Int? { hub.count }

    /// The latest number in the app's journal of structural changes, for `waitForStructureChange`.
    public var changeMarker: Int { hub.journal.sequence }
}
