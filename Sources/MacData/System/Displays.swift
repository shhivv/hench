import CoreGraphics
import Foundation
import HostKit
import MacSystem

/// One active display.
public struct DisplayInfo: Codable, Hashable, Sendable {
    public var id: UInt32
    /// Global bounds in points, top-left origin.
    public var bounds: Rect
    public var main: Bool
    public var builtIn: Bool
    public var asleep: Bool
    public var mirrored: Bool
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
    /// Active displays, main first.
    public static func displays() -> [DisplayInfo] {
        WindowServer.displays().map { display in
            let mode = CGDisplayCopyDisplayMode(display.id)
            let pixelWidth = mode?.pixelWidth ?? Int(CGDisplayPixelsWide(display.id))
            let pixelHeight = mode?.pixelHeight ?? Int(CGDisplayPixelsHigh(display.id))
            let refresh = mode?.refreshRate ?? 0
            return DisplayInfo(
                id: display.id, bounds: display.bounds, main: CGDisplayIsMain(display.id) != 0, builtIn: CGDisplayIsBuiltin(display.id) != 0,
                asleep: CGDisplayIsAsleep(display.id) != 0, mirrored: CGDisplayIsInMirrorSet(display.id) != 0,
                pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                scale: display.bounds.width > 0 ? (Double(pixelWidth) / display.bounds.width * 100).rounded() / 100 : 1,
                refreshHz: refresh > 0 ? refresh : nil
            )
        }
    }
}
