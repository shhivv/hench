import Foundation
import HostKit

/// arc-cua's settle probe for windows read with OCR: the app's front window, a thumbnail of the app's windows
/// over it, and the accessibility notification count (which the caller, holding the app's observer, supplies).
/// Two probes match when the window is the same, no notification arrived and almost no pixels changed.
public struct VisualProbe: Sendable {
    public let pid: Int32
    public let windowID: UInt32?
    public let bounds: Rect?
    public let thumbnail: Thumbnail?
    public let axEvents: Int

    public init(pid: Int32, windowID: UInt32?, bounds: Rect?, thumbnail: Thumbnail?, axEvents: Int) {
        self.pid = pid; self.windowID = windowID; self.bounds = bounds; self.thumbnail = thumbnail; self.axEvents = axEvents
    }

    /// A probe of the app as it is now. Only the app's own windows are pictured, so the user's windows passing
    /// over it are not taken for its reaction.
    public static func capture(pid: Int32, axEvents: Int = 0) async throws -> VisualProbe {
        let windows = AppWindows.onScreen(pid: pid)
        guard let front = windows.first, let bounds = front.bounds else {
            return VisualProbe(pid: pid, windowID: nil, bounds: nil, thumbnail: nil, axEvents: axEvents)
        }
        let thumbnail = try await WindowCapture.thumbnail(of: bounds, windowIDs: windows.map(\.windowID))
        return VisualProbe(pid: pid, windowID: front.windowID, bounds: bounds, thumbnail: thumbnail, axEvents: axEvents)
    }

    /// `capture`, for synchronous callers, waiting at most `timeout` seconds.
    public static func capture(pid: Int32, axEvents: Int = 0, timeout: Double) throws -> VisualProbe {
        try SyncBridge.wait(timeout: timeout) { try await capture(pid: pid, axEvents: axEvents) }
    }

    /// Whether nothing visible happened between the two probes.
    public func matches(_ other: VisualProbe) -> Bool {
        guard pid == other.pid, windowID == other.windowID, bounds == other.bounds, axEvents == other.axEvents else { return false }
        switch (thumbnail, other.thumbnail) {
        case (nil, nil): return true
        case let (a?, b?): return a.looksLike(b)
        default: return false
        }
    }
}
