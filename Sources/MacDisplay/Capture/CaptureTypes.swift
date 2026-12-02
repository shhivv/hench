import CoreGraphics
import Foundation
import HostKit

/// Pixels per point to capture at.
public enum CaptureResolution: String, Sendable, Hashable, Codable {
    /// One pixel per point, as arc-cua captures: small images, cheap OCR.
    case nominal
    /// The display's own pixels (two per point on Retina).
    case best
}

/// A window's image as captured.
public struct CapturedImage: @unchecked Sendable {
    public let image: CGImage
    public let windowID: UInt32
    /// Global bounds of the window the image covers.
    public let windowBounds: Rect
    /// Image pixels per window point.
    public let scale: Double
    public var width: Int { image.width }
    public var height: Int { image.height }
}

/// A PNG of a window: arc-cua's `screenshot` result.
public struct Screenshot: Codable, Hashable, Sendable {
    public let png: Data
    public let width: Int
    public let height: Int
    /// Image pixels per window point: divide a pixel position by it for a window point (arc-cua's `click_at`).
    public let scale: Double
    public let windowID: UInt32
    public let title: String
    /// Global bounds of the window when it was captured.
    public let bounds: Rect

    /// The fields arc-cua's `screenshot` tool returns next to the image.
    public var summary: JSONValue {
        ["width": .number(Double(width)), "height": .number(Double(height)), "scale": .number((scale * 10_000).rounded() / 10_000),
         "window_id": .number(Double(windowID)), "title": .string(title)]
    }
}

/// A small grayscale image of part of the screen, for telling whether a window changed (arc-cua's
/// `window_thumbnail`). Not for perception.
public struct Thumbnail: Hashable, Sendable {
    public let width: Int
    public let height: Int
    /// One byte per pixel, rows top to bottom.
    public let pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width; self.height = height; self.pixels = pixels
    }

    /// arc-cua's `VisualProbe` tolerance: a pixel changed when it moved more than this…
    public static let pixelDelta = 24
    /// …and the image changed when more than this fraction of pixels did, so a blinking caret does not count.
    public static let maxChangedFraction = 0.002

    /// Pixels that differ by more than `pixelDelta`; nil when the sizes differ.
    public func changedPixels(comparedTo other: Thumbnail) -> Int? {
        guard pixels.count == other.pixels.count else { return nil }
        var changed = 0
        for (a, b) in zip(pixels, other.pixels) where abs(Int(a) - Int(b)) > Thumbnail.pixelDelta { changed += 1 }
        return changed
    }

    /// Whether the two show the same thing, within arc-cua's tolerance.
    public func looksLike(_ other: Thumbnail) -> Bool {
        guard let changed = changedPixels(comparedTo: other) else { return false }
        return changed <= max(1, Int(Double(pixels.count) * Thumbnail.maxChangedFraction))
    }
}
