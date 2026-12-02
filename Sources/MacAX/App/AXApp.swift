import AppKit
import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// One app, by process id, read and controlled through accessibility (tier 2 of the channel ladder).
///
/// All of the app's accessibility traffic goes through one serial queue, and every message gives up after the
/// messaging timeout, so one hung app cannot stall another, or the host. Its notifications are observed on a
/// run loop thread of its own. Element ids are numbered per window and stay stable for an element's lifetime.
public final class AXApp: @unchecked Sendable {
    public let pid: pid_t
    public let name: String
    public let bundleID: String?
    /// Seconds before a message to the app gives up.
    public let messagingTimeout: Double
    public let readPreference: ReadPreference
    /// The most elements, and the deepest nesting, one observation reads (arc-cua's limits).
    public var maxElements = 1200
    public var maxDepth = 18
    /// The most time one observation spends reading; past it the snapshot is partial.
    public var readBudget: Double = 10

    let queue: DispatchQueue
    let element: AXElement
    let hub: NotificationHub
    let log = HostLog.logger("ax")
    /// The private whole-subtree read, when this Mac has it and the read preference allows it.
    let hierarchyAPI: HierarchyAPI?
    let isChromium: Bool

    // Touched only on `queue`.
    var windowStates: [UInt32: WindowState] = [:]
    var enabledSwitches: Set<String> = []
    private var released = false

    /// Start working with a running app. Fails with `target_unavailable` when no such app runs and
    /// `permission_denied` without Accessibility.
    public init(pid: pid_t, messagingTimeout: Double = 0.5, readPreference: ReadPreference = .automatic) throws {
        guard AXIsProcessTrusted() else { throw HostError.permission("Accessibility is not granted to the host") }
        guard let app = RunningApps.app(pid), !app.isTerminated else {
            throw HostError(.targetUnavailable, "No app is running with process ID \(pid).")
        }
        self.pid = pid
        self.name = app.localizedName ?? "process \(pid)"
        self.bundleID = app.bundleIdentifier
        self.messagingTimeout = min(1, max(0.25, messagingTimeout))
        self.readPreference = readPreference
        self.queue = DispatchQueue(label: "thirdhand.ax.\(pid)", qos: .userInitiated)
        self.element = AXElement.application(pid)
        self.element.setMessagingTimeout(Float(self.messagingTimeout))
        self.hierarchyAPI = readPreference == .batched ? nil : try? HierarchyAPI.load()
        self.isChromium = RunningApps.isChromium(pid)
        // Journal first, so nothing that happens during the first observation is missed.
        self.hub = NotificationHub(pid: pid)
        hub.start()
    }

    deinit { hub.stop() }

    var timeout: Float { Float(messagingTimeout) }

    /// Run on the app's queue.
    func sync<T>(_ work: () throws -> T) throws -> T {
        try queue.sync {
            guard !released else { throw HostError(.targetUnavailable, "\(name) was released; start working with it again") }
            return try work()
        }
    }

    /// Stop observing the app; its snapshots can no longer be acted on.
    public func release() {
        queue.sync {
            guard !released else { return }
            released = true
            windowStates.removeAll()
        }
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

    /// The latest number in the app's journal of structural changes.
    public var changeMarker: Int { hub.journal.sequence }
}
