import CoreGraphics
import HostKit

/// Conversions between the three spaces a window image lives in: image pixels (top-left origin), window points
/// (relative to the window's top-left corner, what arc-cua's raw-input tools take) and global points.
public enum Coordinates {
    /// A Vision rectangle (normalized 0…1, bottom-left origin) in image pixels (top-left origin).
    public static func imagePixels(fromVision rect: CGRect, imageWidth: Double, imageHeight: Double) -> Rect {
        Rect(
            x: rect.origin.x * imageWidth,
            y: (1 - rect.origin.y - rect.height) * imageHeight,
            width: rect.width * imageWidth,
            height: rect.height * imageHeight
        )
    }

    /// Image pixels of a window's image in global points. Each axis scales on its own, as arc-cua's OCR does,
    /// so an image of a window spanning displays with different scales still maps back onto the window.
    public static func global(fromImagePixels rect: Rect, imageWidth: Double, imageHeight: Double, windowBounds: Rect) -> Rect {
        let scaleX = windowBounds.width / max(imageWidth, 1)
        let scaleY = windowBounds.height / max(imageHeight, 1)
        return Rect(
            x: windowBounds.x + rect.x * scaleX,
            y: windowBounds.y + rect.y * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        )
    }

    /// A pixel of a screenshot as a window point; `scale` is image pixels per window point.
    public static func windowPoint(fromImagePixel pixel: Point, scale: Double) -> Point {
        guard scale > 0 else { return pixel }
        return Point(x: pixel.x / scale, y: pixel.y / scale)
    }

    /// A window point as a pixel of a screenshot taken at `scale`.
    public static func imagePixel(fromWindowPoint point: Point, scale: Double) -> Point {
        Point(x: point.x * scale, y: point.y * scale)
    }

    /// A window point in global coordinates.
    public static func global(fromWindowPoint point: Point, windowBounds: Rect) -> Point {
        Point(x: windowBounds.x + point.x, y: windowBounds.y + point.y)
    }

    /// A global point relative to the window's top-left corner.
    public static func windowPoint(fromGlobal point: Point, windowBounds: Rect) -> Point {
        Point(x: point.x - windowBounds.x, y: point.y - windowBounds.y)
    }

    /// A screenshot pixel straight to a global point.
    public static func global(fromImagePixel pixel: Point, scale: Double, windowBounds: Rect) -> Point {
        global(fromWindowPoint: windowPoint(fromImagePixel: pixel, scale: scale), windowBounds: windowBounds)
    }
}

extension Rect {
    init(_ rect: CGRect) { self.init(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height) }
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
