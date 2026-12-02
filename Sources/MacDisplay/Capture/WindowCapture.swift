import CoreGraphics
import Foundation
import HostKit
import MacSystem
import ScreenCaptureKit

/// Window images through ScreenCaptureKit only. `CGWindowListCreateImage` is obsolete and returns gray images
/// on macOS 27. A window must be on a display (the user's or the virtual one) to be captured: park it first.
public enum WindowCapture {
    /// The window alone, without its shadow.
    public static func image(windowID: UInt32, resolution: CaptureResolution = .nominal) async throws -> CapturedImage {
        try await image(windowID: windowID, resolution: resolution, maxSide: nil)
    }

    /// A PNG of the window with any sheet attached to it, longest side at most `maxSide` (arc-cua's screenshot).
    /// `pid` lets attached sheets be found; without it only the window is captured.
    public static func screenshot(
        windowID: UInt32, pid: Int32? = nil, maxSide: Int = 1568, resolution: CaptureResolution = .nominal
    ) async throws -> Screenshot {
        let sheets = pid.map { AppWindows.attachedSheets(pid: $0, windowID: windowID) } ?? []
        let captured = sheets.isEmpty
            ? try await image(windowID: windowID, resolution: resolution, maxSide: maxSide)
            : try await composite(windowID: windowID, with: sheets, resolution: resolution, maxSide: maxSide)
        return Screenshot(
            png: try ImageEncoding.png(captured.image), width: captured.width, height: captured.height, scale: captured.scale,
            windowID: windowID, title: WindowServer.window(windowID)?.title ?? "", bounds: captured.windowBounds
        )
    }

    /// `screenshot`, for synchronous callers, waiting at most `timeout` seconds.
    public static func screenshot(
        windowID: UInt32, pid: Int32? = nil, maxSide: Int = 1568, resolution: CaptureResolution = .nominal, timeout: Double
    ) throws -> Screenshot {
        try SyncBridge.wait(timeout: timeout) { try await screenshot(windowID: windowID, pid: pid, maxSide: maxSide, resolution: resolution) }
    }

    /// `image`, for synchronous callers, waiting at most `timeout` seconds.
    public static func image(windowID: UInt32, resolution: CaptureResolution = .nominal, timeout: Double) throws -> CapturedImage {
        try SyncBridge.wait(timeout: timeout) { try await image(windowID: windowID, resolution: resolution) }
    }

    /// A small grayscale image of `bounds` showing only `windowIDs` (an app's windows, so its sheets and
    /// popovers count but other apps' windows covering it do not). For settle probes.
    public static func thumbnail(of bounds: Rect, windowIDs: [UInt32], width: Int = 96, height: Int = 64) async throws -> Thumbnail {
        try CaptureErrors.requirePermission()
        let (windows, displays) = try await ShareableContent.shared.lookup(windows: windowIDs)
        guard let display = Self.display(for: bounds, in: displays) else {
            throw HostError(.targetUnavailable, "No display shows the window's bounds")
        }
        let filter = SCContentFilter(display: display, including: windows)
        let configuration = Self.configuration(width: width, height: height)
        configuration.sourceRect = Self.local(bounds, on: display)
        configuration.preservesAspectRatio = false
        let image = try await Self.capture(filter, configuration)
        return Thumbnail(width: width, height: height, pixels: ImageEncoding.grayscale(image, width: width, height: height))
    }

    /// `thumbnail`, for synchronous callers, waiting at most `timeout` seconds.
    public static func thumbnail(of bounds: Rect, windowIDs: [UInt32], width: Int = 96, height: Int = 64, timeout: Double) throws -> Thumbnail {
        try SyncBridge.wait(timeout: timeout) { try await thumbnail(of: bounds, windowIDs: windowIDs, width: width, height: height) }
    }

    // MARK: Capturing

    static func image(windowID: UInt32, resolution: CaptureResolution, maxSide: Int?) async throws -> CapturedImage {
        try CaptureErrors.requirePermission()
        let (windows, _) = try await ShareableContent.shared.lookup(windows: [windowID])
        guard let window = windows.first, let bounds = WindowServer.window(windowID)?.bounds, !bounds.isEmpty else {
            throw ShareableContent.unavailable(windowID)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let (width, height) = Self.pixelSize(bounds, pointPixelScale: Double(filter.pointPixelScale), resolution: resolution, maxSide: maxSide)
        let configuration = Self.configuration(width: width, height: height)
        configuration.ignoreShadowsSingleWindow = true
        configuration.scalesToFit = true
        let image = try await Self.capture(filter, configuration)
        return CapturedImage(image: image, windowID: windowID, windowBounds: bounds, scale: Double(image.width) / bounds.width)
    }

    /// The window and its sheets, composited from the display and cropped to the window (sheets are separate
    /// windows to the window server).
    static func composite(windowID: UInt32, with sheets: [UInt32], resolution: CaptureResolution, maxSide: Int?) async throws -> CapturedImage {
        try CaptureErrors.requirePermission()
        let (windows, displays) = try await ShareableContent.shared.lookup(windows: sheets + [windowID])
        guard let bounds = WindowServer.window(windowID)?.bounds, let display = Self.display(for: bounds, in: displays) else {
            throw ShareableContent.unavailable(windowID)
        }
        let filter = SCContentFilter(display: display, including: windows)
        let (width, height) = Self.pixelSize(bounds, pointPixelScale: Double(filter.pointPixelScale), resolution: resolution, maxSide: maxSide)
        let configuration = Self.configuration(width: width, height: height)
        configuration.sourceRect = Self.local(bounds, on: display)
        let image = try await Self.capture(filter, configuration)
        return CapturedImage(image: image, windowID: windowID, windowBounds: bounds, scale: Double(image.width) / bounds.width)
    }

    private static func capture(_ filter: SCContentFilter, _ configuration: SCStreamConfiguration) async throws -> CGImage {
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw CaptureErrors.from(error)
        }
    }

    private static func configuration(width: Int, height: Int) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, width)
        configuration.height = max(1, height)
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        return configuration
    }

    /// Output size in pixels: points times the chosen scale, shrunk so the longest side fits `maxSide`.
    static func pixelSize(_ bounds: Rect, pointPixelScale: Double, resolution: CaptureResolution, maxSide: Int?) -> (Int, Int) {
        let scale = resolution == .best ? max(1, pointPixelScale) : 1
        var width = bounds.width * scale, height = bounds.height * scale
        if let maxSide, maxSide > 0 {
            let shrink = min(1, Double(maxSide) / max(width, height, 1))
            width *= shrink; height *= shrink
        }
        return (max(1, Int(width.rounded())), max(1, Int(height.rounded())))
    }

    /// The display showing most of `bounds`.
    static func display(for bounds: Rect, in displays: [SCDisplay]) -> SCDisplay? {
        displays.max { a, b in
            (Rect(a.frame).intersection(bounds)?.area ?? 0) < (Rect(b.frame).intersection(bounds)?.area ?? 0)
        }.flatMap { Rect($0.frame).intersects(bounds) ? $0 : nil }
    }

    /// Global bounds in the display's own points, as `sourceRect` takes them.
    private static func local(_ bounds: Rect, on display: SCDisplay) -> CGRect {
        CGRect(x: bounds.x - display.frame.origin.x, y: bounds.y - display.frame.origin.y, width: bounds.width, height: bounds.height)
    }
}
