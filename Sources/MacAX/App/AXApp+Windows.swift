import ApplicationServices
import Foundation
import HostKit
import MacSystem

extension AXApp {
    /// How long an observation waits for a window an app is replacing (a folder opening, a document switching).
    static let windowWaitMs = 1000.0

    /// The app's windows: those on screen front to back, then minimized ones, then a hidden app's. The window
    /// server lists what is on screen; accessibility adds the rest, matched by window id.
    public func windows() throws -> [WindowInfo] {
        try checkRunning()
        let shown = AppWindows.onScreen(pid)
        var seen = Set(shown.map(\.windowID))
        let offScreen: [WindowInfo] = try sync {
            var found: [WindowInfo] = []
            for window in timedElements(element.quick("AXWindows")) {
                guard let id = AppWindows.identify(window, pid: pid), seen.insert(id).inserted else { continue }
                let values = window.values(["AXTitle", "AXMinimized", "AXPosition", "AXSize"])
                let server = WindowServer.window(id)
                found.append(WindowInfo(
                    windowID: id, pid: pid, title: AXCF.string(values["AXTitle"]) ?? server?.title ?? "", onScreen: false,
                    minimized: AXCF.bool(values["AXMinimized"]) == true,
                    bounds: AXCF.bounds(position: values["AXPosition"], size: values["AXSize"]) ?? server?.bounds
                ))
            }
            return found
        }
        return shown + offScreen.filter(\.minimized) + offScreen.filter { !$0.minimized }
    }

    /// The window an observation without a window id reads: the focused window when it is on screen, else the
    /// main or first one; a hidden app's or a minimized window when none is on screen.
    public func resolveWindow() throws -> UInt32 {
        try sync { try root(nil).id }
    }

    struct Root {
        var window: AXElement
        var id: UInt32
        var focused: AXElement?
    }

    /// The accessibility window to read, its window-server id, and the app's focused element (arc-cua's `_root`).
    /// On the queue.
    func root(_ wanted: UInt32?) throws -> Root {
        let deadline = HostClock.nowMs() + Self.windowWaitMs
        while true {
            let shown = AppWindows.onScreen(pid)
            let onScreen = Set(shown.map(\.windowID))
            reassertSwitches()
            var found: Root?
            if let wanted {
                let focused = timedElement(element.quick("AXFocusedUIElement"))
                if let window = axWindow(wanted) {
                    found = Root(window: window, id: wanted, focused: focused)
                } else if !AppWindows.exists(wanted) {
                    try checkRunning()
                    throw HostError(.targetUnavailable,
                                    "\(name)'s window \(wanted) is gone (closed, or replaced by a new one); find the app's window again.")
                }
            } else if !onScreen.isEmpty {
                let focused = timedElement(element.quick("AXFocusedUIElement"))
                var candidates = [element.quick("AXFocusedWindow"), element.quick("AXMainWindow")].map(timedElement)
                candidates.append(focused.flatMap { timedElement($0.quick("AXWindow")) })
                candidates += timedElements(element.quick("AXWindows")).map(Optional.some)
                // The focused window can be on another desktop; observe one the app shows here.
                for candidate in candidates {
                    guard let window = AppWindows.owningWindow(candidate, timeout: timeout),
                          let id = AppWindows.identify(window, pid: pid, among: shown), onScreen.contains(id) else { continue }
                    found = Root(window: window, id: id, focused: focused)
                    break
                }
            } else {
                // Minimized or hidden: the tree is readable and its controls work as they are.
                let windows = timedElements(element.quick("AXWindows"))
                let open = windows.filter { AXCF.bool($0.quick("AXMinimized")) != true }
                for window in open + windows.filter({ !open.contains($0) }) {
                    guard let id = AppWindows.identify(window, pid: pid) else { continue }
                    found = Root(window: window, id: id, focused: nil)
                    break
                }
            }
            if let found { return found }
            if HostClock.nowMs() >= deadline { throw try noWindow(wanted, anyOnScreen: !onScreen.isEmpty) }
            // Nothing announces a replacement window reliably; a short bounded poll does.
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// The accessibility window with this window-server id.
    func axWindow(_ id: UInt32) -> AXElement? {
        timedElements(element.quick("AXWindows")).first { AppWindows.identify($0, pid: pid) == id }
    }

    private func noWindow(_ wanted: UInt32?, anyOnScreen: Bool) throws -> HostError {
        try checkRunning()
        if ScreenLock.isLocked {
            return HostError(.targetUnavailable, "The screen is locked; \(name)'s windows can't be read until it is unlocked.",
                             details: ["screen_locked": true])
        }
        if case .failure(let failure) = element.attribute("AXWindows") {
            return HostError(.targetUnavailable,
                             "\(name) didn't answer accessibility for its windows (AX error \(failure.error.rawValue)); try again shortly.")
        }
        if let wanted { return HostError(.targetUnavailable, "\(name)'s window \(wanted) exposes no accessibility tree.") }
        if !anyOnScreen, AXCF.elements(element.quick("AXWindows")).isEmpty {
            return HostError(.targetUnavailable, "\(name) has no open window.")
        }
        return HostError(.targetUnavailable, "\(name) exposes no on-screen window to accessibility.")
    }
}
