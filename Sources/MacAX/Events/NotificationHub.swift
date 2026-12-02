import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// One app's accessibility notifications, observed on a run loop thread of its own. It keeps two things:
/// a count of the notifications that show the app reacting (the settle signal, arc-cua's AXEventMonitor) and
/// a journal of structural changes (arc-cua's ChangeJournal).
final class NotificationHub: SettleSignal, @unchecked Sendable {
    /// Notifications that count as the app reacting, on the application element.
    static let reactions = [
        "AXFocusedUIElementChanged", "AXFocusedWindowChanged", "AXMainWindowChanged", "AXWindowCreated", "AXCreated",
        "AXUIElementDestroyed", "AXValueChanged", "AXTitleChanged", "AXSelectedChildrenChanged", "AXSelectedRowsChanged",
        "AXSelectedTextChanged", "AXRowCountChanged", "AXLayoutChanged", "AXMenuOpened", "AXMenuClosed",
        // New to arc-cua: a control or page reporting work in progress.
        "AXElementBusyChanged",
    ]
    /// A web page posts its notifications on its web area, not on the application. AXLoadComplete and
    /// AXElementBusyChanged come from macOS 26's web constants (AXWebConstants.h, AXNotificationConstants.h).
    static let webReactions = [
        "AXValueChanged", "AXSelectedTextChanged", "AXFocusedUIElementChanged", "AXLayoutComplete", "AXCreated",
        "AXUIElementDestroyed", "AXSelectedChildrenChanged", "AXRowCountChanged", "AXTitleChanged",
        "AXLoadComplete", "AXElementBusyChanged",
    ]

    let pid: pid_t
    let journal = ChangeJournal()
    private let condition = NSCondition()
    private var reactionCount = 0
    private var observer: AXObserver?
    private let thread: RunLoopThread
    private let reactionNames: Set<String>
    private var watched: Set<AXElement> = []
    private(set) var available = false
    private var stopped = false
    private let log = HostLog.logger("ax")

    init(pid: pid_t) {
        self.pid = pid
        self.thread = RunLoopThread(name: "thirdhand.ax.events.\(pid)")
        self.reactionNames = Set(Self.reactions + Self.webReactions)
    }

    /// Subscribe; waits up to `timeout` seconds so nothing that happens during the first observation is missed.
    func start(timeout: Double = 1.0) {
        thread.performAndWait(timeout: timeout) { [self] in subscribe() }
    }

    private func subscribe() {
        var created: AXObserver?
        let error = AXObserverCreate(pid, notificationCallback, &created)
        guard error == .success, let created else {
            log.debug("AXObserverCreate failed pid=\(self.pid, privacy: .public) error=\(error.rawValue, privacy: .public)")
            return
        }
        let app = AXElement.application(pid)
        app.setMessagingTimeout(0.25)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var subscribed = 0
        for name in Set(Self.reactions + ChangeJournal.structural) {
            if AXObserverAddNotification(created, app.raw, name as CFString, refcon) == .success { subscribed += 1 }
        }
        CFRunLoopAddSource(thread.loop, AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        condition.withLock { available = subscribed > 0 }
    }

    /// Also count `names` posted on `element` (a web area, which does not post them to the application).
    func watch(_ element: AXElement, names: [String] = NotificationHub.webReactions) {
        thread.perform { [self] in
            guard let observer, watched.insert(element).inserted else { return }
            element.setMessagingTimeout(0.25)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            for name in names { AXObserverAddNotification(observer, element.raw, name as CFString, refcon) }
        }
    }

    fileprivate func received(_ name: String, element: AXElement) {
        if reactionNames.contains(name) {
            condition.withLock {
                reactionCount += 1
                condition.broadcast()
            }
        }
        guard ChangeJournal.structural.contains(name) else { return }
        element.setMessagingTimeout(0.1)
        // A destroyed element no longer reports its role: one of a window's parts going away is not a
        // structural change on its own.
        let role = AXCF.string(element.quick("AXRole")) ?? ""
        if ChangeJournal.isStructural(name, role: role) { journal.record(name, role: role) }
    }

    // MARK: SettleSignal

    var count: Int? { condition.withLock { available ? reactionCount : nil } }

    func wait(whileCountIs value: Int, untilMs deadline: Double) -> Int? {
        condition.lock()
        defer { condition.unlock() }
        guard available else { return nil }
        while reactionCount == value {
            let remaining = deadline - HostClock.nowMs()
            if remaining <= 0 { break }
            _ = condition.wait(until: Date(timeIntervalSinceNow: remaining / 1000))
        }
        return reactionCount
    }

    func nowMs() -> Double { HostClock.nowMs() }

    /// Stop observing and end the thread; later calls do nothing.
    func stop() {
        let first = condition.withLock { () -> Bool in
            defer { stopped = true }
            return !stopped
        }
        guard first else { return }
        thread.performAndWait(timeout: 1) { [self] in
            if let observer { CFRunLoopRemoveSource(thread.loop, AXObserverGetRunLoopSource(observer), .defaultMode) }
            observer = nil
        }
        condition.withLock { available = false }
        thread.stop()
    }
}

/// The observer's C callback; `refcon` is the hub, kept alive until `stop` removes the observer.
private let notificationCallback: AXObserverCallback = { _, element, name, refcon in
    guard let refcon else { return }
    Unmanaged<NotificationHub>.fromOpaque(refcon).takeUnretainedValue().received(name as String, element: AXElement(element))
}
