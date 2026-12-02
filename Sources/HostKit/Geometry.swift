import Foundation

/// A point in global screen coordinates (points, origin at the top left of the main display),
/// unless a type says it is window-relative.
public struct Point: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public static let zero = Point(x: 0, y: 0)
}

/// A rectangle in global screen coordinates (points, top-left origin).
public struct Rect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var origin: Point { Point(x: x, y: y) }
    public var center: Point { Point(x: x + width / 2, y: y + height / 2) }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public var area: Double { max(0, width) * max(0, height) }

    public func contains(_ point: Point) -> Bool {
        point.x >= x && point.x < maxX && point.y >= y && point.y < maxY
    }

    public func intersection(_ other: Rect) -> Rect? {
        let left = max(x, other.x), top = max(y, other.y)
        let right = min(maxX, other.maxX), bottom = min(maxY, other.maxY)
        guard right > left, bottom > top else { return nil }
        return Rect(x: left, y: top, width: right - left, height: bottom - top)
    }

    public func intersects(_ other: Rect) -> Bool { intersection(other) != nil }

    /// Rounded to a tenth of a point, as results are reported.
    public var rounded: Rect {
        func r(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        return Rect(x: r(x), y: r(y), width: r(width), height: r(height))
    }
}

/// Milliseconds on a monotonic clock, for elapsed times.
public enum HostClock {
    public static func nowMs() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000
    }

    /// Wall-clock milliseconds since 1970, for records.
    public static func epochMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    public static func elapsedMs(since start: Double) -> Double {
        ((nowMs() - start) * 10).rounded() / 10
    }
}
