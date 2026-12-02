import CoreGraphics
import Foundation
import HostKit

/// Keeps the virtual display out of the user's way. macOS attaches a new display next to the main display,
/// pushing any display already there; the user's displays are put back where they were and the virtual display
/// goes to the right of all of them, never overlapping one and never mirroring.
enum DisplayPlacement {
    struct Plan: Equatable {
        /// Global origin for the virtual display.
        var virtualOrigin: Point
        /// The user's displays that moved, with the origin each goes back to.
        var restore: [CGDirectDisplayID: Point]
    }

    /// What to change, or nil when the virtual display already sits clear of the user's displays and none moved.
    /// `before` and `after` are the user's displays (not the virtual one) before and after it was attached.
    static func plan(virtual: Rect, before: [CGDirectDisplayID: Rect], after: [CGDirectDisplayID: Rect]) -> Plan? {
        var restore: [CGDirectDisplayID: Point] = [:]
        for (id, was) in before {
            guard let now = after[id] else { continue }
            if abs(now.x - was.x) > 0.5 || abs(now.y - was.y) > 0.5 { restore[id] = was.origin }
        }
        // Where the user's displays will be once put back.
        let real = after.map { id, now in before[id] ?? now }
        let overlaps = real.contains { $0.intersects(virtual) }
        guard !restore.isEmpty || overlaps, let rightmost = real.max(by: { $0.maxX < $1.maxX }) else { return nil }
        return Plan(virtualOrigin: Point(x: rightmost.maxX, y: rightmost.y), restore: restore)
    }

    /// Applies a plan, and turns mirroring off for the virtual display. Lasts for the login session, so the user's
    /// displays stay where they were put back; the virtual display's own entry ends with it.
    static func apply(_ plan: Plan?, virtualID: CGDirectDisplayID, unmirror: Bool) -> CGError {
        guard plan != nil || unmirror else { return .success }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return .failure }
        if let plan {
            for (id, origin) in plan.restore { CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y)) }
            CGConfigureDisplayOrigin(config, virtualID, Int32(plan.virtualOrigin.x), Int32(plan.virtualOrigin.y))
        }
        if unmirror { CGConfigureDisplayMirrorOfDisplay(config, virtualID, kCGNullDirectDisplay) }
        return CGCompleteDisplayConfiguration(config, .forSession)
    }
}
