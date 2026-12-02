import AppKit
import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// What addressing input needs to know about an app's windows. The live directory asks the window server
/// and accessibility; tests supply their own.
protocol WindowDirectory: Sendable {
    func isRunning(_ pid: pid_t) -> Bool
    func name(of pid: pid_t) -> String
    /// The app's normal windows on a display (the user's or the host's invisible one), front to back.
    func onScreenWindows(of pid: pid_t) -> [WindowInfo]
    /// Whether the window server still knows the window: on a display, minimized or hidden.
    func exists(_ window: UInt32) -> Bool
    /// Sheets and drawers attached to a window. They are windows of their own to the window server.
    func attachedWindows(of window: UInt32, pid: pid_t) -> [UInt32]
    /// The app's focused window, as accessibility reports it.
    func focusedWindow(of pid: pid_t) -> UInt32?
}

/// Picks the window input is addressed to, as arc-cua's `_input_window` does, and refuses points outside it.
enum InputAddressing {
    /// With a window id: that window, or the attached sheet under the point (a sheet takes its window's input;
    /// without a point, the frontmost sheet). Without one: the window under the point, else the key window.
    static func window(for target: InputTarget, at point: Point?, in directory: WindowDirectory) throws -> WindowInfo {
        let pid = target.pid
        guard directory.isRunning(pid) else {
            throw HostError(.targetUnavailable, "No app is running with process ID \(pid).")
        }
        let name = directory.name(of: pid)
        let windows = directory.onScreenWindows(of: pid)
        guard let id = target.windowID else {
            guard let point else { return try keyWindow(of: pid, name: name, windows: windows, in: directory) }
            if let bounds = target.windowBounds, !contains(bounds, point) { throw outside(point, name: name, window: nil) }
            guard let window = windows.first(where: { $0.bounds.map { contains($0, point) } ?? false }) else {
                throw HostError(.unsupportedAction, "The target is outside \(name)'s visible windows", details: pointDetails(point))
            }
            return window
        }
        guard let window = windows.first(where: { $0.windowID == id }) else {
            if directory.exists(id) {
                throw HostError(.targetUnavailable, "\(name)'s window \(id) is not on a display; park it first",
                                details: ["window_id": .number(Double(id)), "reason": "not_on_display"])
            }
            throw HostError(.targetUnavailable, "\(name)'s window \(id) is gone (closed, or replaced by a new one); find the app's window again.",
                            details: ["window_id": .number(Double(id)), "reason": "gone"])
        }
        let attached = Set(directory.attachedWindows(of: id, pid: pid))
        let sheets = windows.filter { attached.contains($0.windowID) }
        guard let point else { return sheets.first ?? window }
        for sheet in sheets where sheet.bounds.map({ contains($0, point) }) ?? false { return sheet }
        // The caller's bounds are what it computed the point from; the window server's otherwise.
        guard let bounds = target.windowBounds ?? window.bounds, !contains(bounds, point) else { return window }
        throw outside(point, name: name, window: id)
    }

    /// The window keys go to: the app's focused window when it is on a display, else its frontmost.
    static func keyWindow(of pid: pid_t, name: String, windows: [WindowInfo], in directory: WindowDirectory) throws -> WindowInfo {
        guard let first = windows.first else {
            throw HostError(.targetUnavailable, "\(name) has no open window on this desktop.")
        }
        let focused = directory.focusedWindow(of: pid)
        return windows.first { $0.windowID == focused } ?? first
    }

    /// Inclusive of the edges, as arc-cua's check is.
    static func contains(_ bounds: Rect, _ point: Point) -> Bool {
        point.x >= bounds.x && point.x <= bounds.maxX && point.y >= bounds.y && point.y <= bounds.maxY
    }

    static func outside(_ point: Point, name: String, window: UInt32?) -> HostError {
        let message = window.map { "The point is outside \(name)'s window \($0)" } ?? "The point is outside \(name)'s window"
        return HostError(.unsupportedAction, message, details: pointDetails(point))
    }

    static func pointDetails(_ point: Point) -> [String: JSONValue] {
        ["x": .number(point.x), "y": .number(point.y)]
    }
}

/// The live window directory: the window server for windows on a display, accessibility for focus and sheets.
struct LiveWindowDirectory: WindowDirectory {
    /// Seconds an accessibility read may take before the app counts as busy.
    static let messagingTimeout: Float = 0.5

    func isRunning(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    func name(of pid: pid_t) -> String {
        NSRunningApplication(processIdentifier: pid)?.localizedName ?? "process \(pid)"
    }

    func onScreenWindows(of pid: pid_t) -> [WindowInfo] {
        WindowServer.onScreenWindows().filter { $0.pid == pid && $0.layer == 0 }
    }

    func exists(_ window: UInt32) -> Bool { WindowServer.window(window) != nil }

    func attachedWindows(of window: UInt32, pid: pid_t) -> [UInt32] {
        guard let element = LiveWindowDirectory.axWindow(window, pid: pid) else { return [] }
        return element.children.filter { [kAXSheetRole, kAXDrawerRole].contains($0.role ?? "") }.compactMap(\.windowID)
    }

    func focusedWindow(of pid: pid_t) -> UInt32? {
        LiveWindowDirectory.app(pid).element(kAXFocusedWindowAttribute)?.windowID
    }

    /// The window that holds the user's keys in their app: its focused window, else its frontmost.
    func userKeyWindow(of pid: pid_t) -> UInt32? {
        focusedWindow(of: pid) ?? onScreenWindows(of: pid).first?.windowID
    }

    static func app(_ pid: pid_t) -> AXElement {
        let app = AXElement.application(pid)
        app.setMessagingTimeout(messagingTimeout)
        return app
    }

    static func axWindow(_ window: UInt32, pid: pid_t) -> AXElement? {
        app(pid).elements(kAXWindowsAttribute).first { $0.windowID == window }
    }
}
