import CoreGraphics
import Foundation
import HostKit
import MacSystem

/// An app's windows as arc-cua counts them: normal (layer 0), not transparent, and at least 80 points each way,
/// so that the invisible windows apps keep on screen (drag images, status overlays) are never observed.
enum AppWindows {
    static let minimumSide = 80.0

    /// The app's usable windows on screen, front to back. It reads the window list itself because
    /// `WindowInfo` carries no alpha.
    static func onScreen(_ pid: pid_t) -> [WindowInfo] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { entry in
            guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0 == 0,
                  (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let number = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value, number > 0,
                  let dictionary = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
                  rect.width >= minimumSide, rect.height >= minimumSide else { return nil }
            return WindowInfo(
                windowID: number, pid: pid, title: entry[kCGWindowName as String] as? String ?? "", onScreen: true,
                bounds: Rect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
            )
        }
    }

    /// Whether the window still exists (open, minimized or hidden), not closed.
    static func exists(_ id: UInt32) -> Bool { WindowServer.window(id) != nil }

    /// The window-server id of an accessibility window: the id accessibility reports, else the app's window with
    /// the same frame (and title, when both have one). `among` limits the match; otherwise any of the app's windows.
    static func identify(_ window: AXElement, pid: pid_t, among: [WindowInfo]? = nil) -> UInt32? {
        if let id = window.windowID { return id }
        guard let frame = AXCF.bounds(position: window.quick("AXPosition"), size: window.quick("AXSize")) else { return nil }
        let title = AXCF.string(window.quick("AXTitle")) ?? ""
        let candidates = among ?? WindowServer.windows(of: pid)
        return candidates.first { candidate in
            guard let bounds = candidate.bounds, sameFrame(frame, bounds) else { return false }
            return title.isEmpty || candidate.title.isEmpty || title == candidate.title
        }?.windowID
    }

    static func sameFrame(_ a: Rect, _ b: Rect) -> Bool {
        abs(a.x - b.x) <= 1 && abs(a.y - b.y) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    /// The window an element belongs to. While a sheet is open the app reports the sheet as its focused window;
    /// the window to observe is the one it is attached to.
    static func owningWindow(_ element: AXElement?, timeout: Float) -> AXElement? {
        var current = element
        for _ in 0..<4 {
            guard let element = current, let role = AXCF.string(element.quick("AXRole")), role == "AXSheet" || role == "AXDrawer" else {
                return current
            }
            current = AXCF.element(element.quick("AXParent"))?.timed(timeout)
        }
        return current
    }
}
