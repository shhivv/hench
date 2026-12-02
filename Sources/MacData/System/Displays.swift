import CoreGraphics
import Foundation
import HostKit

/// One connected display.
public struct DisplayInfo: Codable, Hashable, Sendable {
    public var id: UInt32
    /// Global bounds in points, top-left origin.
    public var bounds: Rect
    public var main: Bool
    public var builtIn: Bool
    /// Asleep displays are connected but show nothing (and do not count for screenshots).
    public var asleep: Bool
    public var mirrored: Bool
    /// 0 when the display is asleep and reports no mode.
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Pixels per point (2 on Retina).
    public var scale: Double
    public var refreshHz: Double?

    enum CodingKeys: String, CodingKey {
        case id, bounds, main, asleep, mirrored, scale
        case builtIn = "built_in", pixelWidth = "pixel_width", pixelHeight = "pixel_height", refreshHz = "refresh_hz"
    }
}

extension SystemState {
    /// Connected displays, main first, including asleep ones. (MacSystem's `WindowServer.displays()` lists
    /// active displays only, which is empty while the screen sleeps.)
    public static func displays() -> [DisplayInfo] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(info).sorted { $0.main && !$1.main }
    }

    static func info(_ id: CGDirectDisplayID) -> DisplayInfo {
        let rect = CGDisplayBounds(id)
        let mode = CGDisplayCopyDisplayMode(id)
        let pixelWidth = mode?.pixelWidth ?? Int(CGDisplayPixelsWide(id))
        let pixelHeight = mode?.pixelHeight ?? Int(CGDisplayPixelsHigh(id))
        let refresh = mode?.refreshRate ?? 0
        return DisplayInfo(
            id: id, bounds: Rect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height),
            main: CGDisplayIsMain(id) != 0, builtIn: CGDisplayIsBuiltin(id) != 0,
            asleep: CGDisplayIsAsleep(id) != 0, mirrored: CGDisplayIsInMirrorSet(id) != 0,
            pixelWidth: pixelWidth, pixelHeight: pixelHeight,
            scale: rect.width > 0 && pixelWidth > 0 ? (Double(pixelWidth) / rect.width * 100).rounded() / 100 : 1,
            refreshHz: refresh > 0 ? refresh : nil
        )
    }
}
