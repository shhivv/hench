import CoreGraphics
import Foundation
import HostKit
import MacSystem
import ScreenCaptureKit

/// ScreenCaptureKit's list of windows and displays. Listing them is the slow part of a capture, so the last
/// list is reused while it still describes what is asked for: every window present, with the frame the window
/// server reports now, and displays where they are now. Anything else lists again.
final class ShareableContent: @unchecked Sendable {
    static let shared = ShareableContent()

    private let lock = NSLock()
    private var cached: SCShareableContent?

    /// The windows, in the order asked, and the displays; `windowNotFound` when one is not on a display.
    func lookup(windows ids: [UInt32]) async throws -> (windows: [SCWindow], displays: [SCDisplay]) {
        if let content = lock.withLock({ cached }), let found = Self.match(ids, in: content) {
            return (found, content.displays)
        }
        let content = try await Self.fetch()
        lock.withLock { cached = content }
        guard let found = Self.match(ids, in: content) else {
            let missing = ids.first { id in !content.windows.contains { $0.windowID == id } } ?? 0
            throw Self.unavailable(missing)
        }
        return (found, content.displays)
    }

    /// Drop the cached list, as after the display arrangement changes.
    func invalidate() {
        lock.withLock { cached = nil }
    }

    private static func match(_ ids: [UInt32], in content: SCShareableContent) -> [SCWindow]? {
        var found: [SCWindow] = []
        for id in ids {
            guard let window = content.windows.first(where: { $0.windowID == id }),
                  let now = WindowServer.window(id)?.bounds, same(Rect(window.frame), now) else { return nil }
            found.append(window)
        }
        for display in content.displays where !same(Rect(display.frame), Rect(CGDisplayBounds(display.displayID))) { return nil }
        return found
    }

    private static func same(_ a: Rect, _ b: Rect) -> Bool {
        abs(a.x - b.x) < 0.5 && abs(a.y - b.y) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    private static func fetch() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            throw CaptureErrors.from(error)
        }
    }

    static func unavailable(_ id: UInt32) -> HostError {
        guard let info = WindowServer.window(id) else {
            return HostError(.windowNotFound, "Window \(id) no longer exists", details: ["window_id": .number(Double(id))])
        }
        if !info.onScreen {
            return HostError(.targetUnavailable, "Window \(id) is not on a display (minimized, or its app hidden); park it first",
                             details: ["window_id": .number(Double(id)), "pid": .number(Double(info.pid))])
        }
        return HostError(.targetUnavailable, "Screen capture does not list window \(id)", details: ["window_id": .number(Double(id))])
    }
}

enum CaptureErrors {
    static func requirePermission() throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw HostError(.permissionDenied, "Screen Recording is not granted to the host, so it cannot capture windows")
        }
    }

    static func from(_ error: Error) -> HostError {
        if let error = error as? HostError { return error }
        if let error = error as? SCStreamError, error.code == .userDeclined {
            return HostError(.permissionDenied, "Screen Recording was declined: \(error.localizedDescription)")
        }
        return HostError(.internalError, "Screen capture failed: \(error.localizedDescription)")
    }
}
