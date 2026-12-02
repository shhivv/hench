import Foundation
import HostKit

/// Numbers the structural changes one app reports (arc-cua's macos_changes): a window, sheet or menu that
/// came or went, or focus moving to another window. A snapshot records the latest number; just before acting
/// on it, the changes after that number say whether the app's structure moved under it. Value and selection
/// changes are not journaled: the target's own semantic guard catches those.
final class ChangeJournal: @unchecked Sendable {
    struct Change: Hashable, Sendable {
        var sequence: Int
        var notification: String
        var role: String
        var atMs: Double

        /// As arc reports it in a "changed" result: "AXSheetCreated AXSheet".
        var summary: String { "\(notification) \(role)".trimmingCharacters(in: .whitespaces) }
    }

    /// Notifications that change an app's structure.
    static let structural = [
        "AXWindowCreated", "AXSheetCreated", "AXDrawerCreated", "AXFocusedWindowChanged", "AXMainWindowChanged",
        "AXMenuOpened", "AXMenuClosed", "AXWindowMiniaturized", "AXWindowDeminiaturized", "AXApplicationHidden",
        "AXApplicationShown", "AXCreated", "AXUIElementDestroyed",
    ]
    /// AXCreated and AXUIElementDestroyed also fire for small parts of a window (rows, web nodes); of those,
    /// only these roles change the structure.
    static let containerRoles: Set<String> = ["AXWindow", "AXSheet", "AXDrawer", "AXDialog", "AXPopover", "AXMenu"]
    static let filtered: Set<String> = ["AXCreated", "AXUIElementDestroyed"]

    private let condition = NSCondition()
    private var changes: [Change] = []
    private var latest = 0
    private let history: Int

    init(history: Int = 256) { self.history = history }

    /// Whether a notification with this element role belongs in the journal.
    static func isStructural(_ notification: String, role: String) -> Bool {
        guard structural.contains(notification) else { return false }
        return !filtered.contains(notification) || containerRoles.contains(role)
    }

    /// Number of the latest change; a snapshot records it to compare later.
    var sequence: Int { condition.withLock { latest } }

    func record(_ notification: String, role: String, atMs: Double = HostClock.nowMs()) {
        condition.withLock {
            latest += 1
            changes.append(Change(sequence: latest, notification: notification, role: role, atMs: atMs))
            if changes.count > history { changes.removeFirst(changes.count - history) }
            condition.broadcast()
        }
    }

    /// Changes after `sequence`, oldest first.
    func since(_ sequence: Int) -> [Change] {
        condition.withLock { changes.filter { $0.sequence > sequence } }
    }

    /// Wait until a change after `sequence` arrives or the monotonic deadline passes; the latest number.
    func wait(after sequence: Int, untilMs deadline: Double) -> Int {
        condition.lock()
        defer { condition.unlock() }
        while latest <= sequence {
            let remaining = deadline - HostClock.nowMs()
            if remaining <= 0 { break }
            _ = condition.wait(until: Date(timeIntervalSinceNow: remaining / 1000))
        }
        return latest
    }
}
