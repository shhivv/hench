import ApplicationServices
import CoreGraphics
import Foundation
import HostKit
import MacSystem

/// An app's windows as both the window server and accessibility see them, matched by window id.
public enum AppWindows {
    /// Seconds before an accessibility message to the app gives up, so a hung app cannot stall the host.
    static let messagingTimeout: Float = 1.0

    /// Normal windows of the app on a display, front to back, ignoring transparent and tiny ones
    /// (arc-cua's `on_screen_windows`). Parked windows are included; `WindowParking.marked` marks them.
    public static func onScreen(pid: Int32) -> [WindowInfo] {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return raw.compactMap { entry in
            guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0 == 0,
                  (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value, id > 0,
                  let dictionary = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dictionary), rect.width >= 80, rect.height >= 80 else { return nil }
            return WindowInfo(windowID: id, pid: pid, title: entry[kCGWindowName as String] as? String ?? "", onScreen: true, bounds: Rect(rect))
        }
    }

    /// The application's accessibility element, with the host's messaging timeout.
    static func application(_ pid: Int32) -> AXElement {
        let app = AXElement.application(pid)
        app.setMessagingTimeout(messagingTimeout)
        return app
    }

    /// The app's accessibility window for a window id: by the id accessibility reports, else (for windows
    /// that report none) by the window server's frame and title for that id (arc-cua's `find_ax_window`).
    public static func axWindow(pid: Int32, windowID: UInt32) -> AXElement? {
        let windows = application(pid).elements(kAXWindowsAttribute)
        var unidentified: [AXElement] = []
        for window in windows {
            switch window.windowID {
            case windowID?: return window
            case nil: unidentified.append(window)
            default: continue
            }
        }
        guard !unidentified.isEmpty, let known = known(windowID), let bounds = known.bounds else { return nil }
        return unidentified.first { window in
            guard let frame = window.frame, sameFrame(frame, bounds) else { return false }
            let title = window.title ?? ""
            return title.isEmpty || known.title.isEmpty || title == known.title
        }
    }

    /// The window id of an accessibility window: the one accessibility reports, else the app's window with the
    /// same frame and title (arc-cua's `identify_ax_window`).
    public static func windowID(of window: AXElement, pid: Int32) -> UInt32? {
        if let id = window.windowID { return id }
        guard let frame = window.frame else { return nil }
        let title = window.title ?? ""
        return WindowServer.windows(of: pid).first { info in
            guard let bounds = info.bounds, sameFrame(frame, bounds) else { return false }
            return title.isEmpty || info.title.isEmpty || title == info.title
        }?.windowID
    }

    /// Sheets and drawers attached to a window that are on a display, front to back. They are separate
    /// windows to the window server, so a capture of the window alone would miss them.
    public static func attachedSheets(pid: Int32, windowID: UInt32) -> [UInt32] {
        guard let window = axWindow(pid: pid, windowID: windowID) else { return [] }
        let attached = Set(window.children.compactMap { child -> UInt32? in
            guard let role = child.role, role == "AXSheet" || role == "AXDrawer" else { return nil }
            return child.windowID
        })
        guard !attached.isEmpty else { return [] }
        return onScreen(pid: pid).map(\.windowID).filter(attached.contains)
    }

    /// The window server's record of a window, on screen or not. On macOS 27 `WindowServer.window` (a list
    /// relative to the id) omits minimized windows and a hidden app's windows; the full list still has them.
    static func known(_ id: UInt32) -> WindowInfo? {
        WindowServer.window(id) ?? WindowServer.allWindows().first { $0.windowID == id }
    }

    static func sameFrame(_ a: Rect, _ b: Rect) -> Bool {
        abs(a.x - b.x) <= 1 && abs(a.y - b.y) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }
}
