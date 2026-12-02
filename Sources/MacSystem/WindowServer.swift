import AppKit
import CoreGraphics
import Foundation
import HostKit

/// The window server's view of windows (public CGWindowList). It knows on-screen windows of every app,
/// front to back, with ids, owners, layers and bounds. Minimized windows and a hidden app's windows are
/// not on screen: find those through accessibility (MacAX) and match them by `AXElement.windowID`.
public enum WindowServer {
    /// Windows on screen, front to back. Layer 0 is normal app windows.
    public static func onScreenWindows(includeDesktop: Bool = false) -> [WindowInfo] {
        var options: CGWindowListOption = [.optionOnScreenOnly]
        if !includeDesktop { options.insert(.excludeDesktopElements) }
        return list(options, relativeTo: kCGNullWindowID)
    }

    /// Every window the window server knows, on screen or not.
    public static func allWindows() -> [WindowInfo] {
        list([.optionAll], relativeTo: kCGNullWindowID)
    }

    /// One app's windows: on screen first, front to back, then the rest. Only normal (layer 0) windows by default.
    public static func windows(of pid: pid_t, normalOnly: Bool = true) -> [WindowInfo] {
        let all = allWindows().filter { $0.pid == pid && (!normalOnly || $0.layer == 0) }
        return all.filter(\.onScreen) + all.filter { !$0.onScreen }
    }

    /// One window by id, on screen or not. On macOS 27 the single-window query returns nothing for a minimized
    /// window or a hidden app's, so those are looked up in the full list.
    public static func window(_ id: UInt32) -> WindowInfo? {
        if let shown = list([.optionIncludingWindow], relativeTo: CGWindowID(id)).first(where: { $0.windowID == id }) { return shown }
        return allWindows().first { $0.windowID == id }
    }

    /// The app whose window is frontmost on screen at layer 0.
    public static func frontWindow() -> WindowInfo? {
        onScreenWindows().first { $0.layer == 0 }
    }

    static func list(_ options: CGWindowListOption, relativeTo window: CGWindowID) -> [WindowInfo] {
        guard let raw = CGWindowListCopyWindowInfo(options, window) as? [[String: Any]] else { return [] }
        return raw.compactMap(info)
    }

    static func info(_ entry: [String: Any]) -> WindowInfo? {
        guard let number = entry[kCGWindowNumber as String] as? NSNumber,
              let owner = entry[kCGWindowOwnerPID as String] as? NSNumber else { return nil }
        var bounds: Rect?
        if let dictionary = entry[kCGWindowBounds as String] as? NSDictionary,
           let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary) {
            bounds = Rect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
        }
        return WindowInfo(
            windowID: number.uint32Value,
            pid: owner.int32Value,
            title: entry[kCGWindowName as String] as? String ?? "",
            onScreen: (entry[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false,
            bounds: bounds,
            layer: (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
        )
    }

    /// Global bounds of every display, main display first (top-left origin, points).
    public static func displays() -> [(id: CGDirectDisplayID, bounds: Rect)] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        let main = CGMainDisplayID()
        return ids.prefix(Int(count)).sorted { a, _ in a == main }.map { id in
            let rect = CGDisplayBounds(id)
            return (id, Rect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height))
        }
    }
}
