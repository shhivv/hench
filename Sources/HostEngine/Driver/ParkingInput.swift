import Foundation
import HostKit
import MacDisplay
import MacSystem

/// Input that first brings its window onto a display: a minimized window, or a hidden app's, is parked on the
/// virtual display (out of the user's sight) before the events go to it. Points given for the window where it was
/// are moved with it. Accessibility actions never park; only input that needs a window on a display does.
struct ParkingInput: InputDelivering {
    let base: InputDelivering
    let parking: WindowParking
    let ledger: LedgerRecorder?

    /// The target as it is now on a display, and how far its window moved to get there.
    private func prepare(_ target: InputTarget) throws -> (InputTarget, dx: Double, dy: Double) {
        guard let window = target.windowID, parking.needsParking(pid: target.pid, windowID: window) else { return (target, 0, 0) }
        let before = target.windowBounds ?? WindowServer.window(window)?.bounds
        _ = try parking.park(pid: target.pid, windowID: window, ledger: ledger)
        var moved = target
        moved.windowBounds = WindowServer.window(window)?.bounds ?? target.windowBounds
        guard let before, let after = moved.windowBounds else { return (moved, 0, 0) }
        return (moved, after.x - before.x, after.y - before.y)
    }

    func click(_ target: InputTarget, at point: Point, button: MouseButton, count: Int, modifiers: KeyModifiers) throws -> ChannelUse {
        let (target, dx, dy) = try prepare(target)
        return try base.click(target, at: Point(x: point.x + dx, y: point.y + dy), button: button, count: count, modifiers: modifiers)
    }

    func drag(_ target: InputTarget, along path: [Point], modifiers: KeyModifiers) throws -> ChannelUse {
        let (target, dx, dy) = try prepare(target)
        return try base.drag(target, along: path.map { Point(x: $0.x + dx, y: $0.y + dy) }, modifiers: modifiers)
    }

    func scroll(_ target: InputTarget, at point: Point, dx scrollX: Double, dy scrollY: Double) throws -> ChannelUse {
        let (target, dx, dy) = try prepare(target)
        return try base.scroll(target, at: Point(x: point.x + dx, y: point.y + dy), dx: scrollX, dy: scrollY)
    }

    func press(_ target: InputTarget, chord: KeyChord) throws -> ChannelUse {
        try base.press(try prepare(target).0, chord: chord)
    }

    /// A minimized or hidden window cannot be key: it is parked first, like any window input goes to.
    func withKeyFocus(_ target: InputTarget, _ body: () throws -> Void) throws {
        try base.withKeyFocus(try prepare(target).0, body)
    }

    func type(_ target: InputTarget, text: String) throws -> ChannelUse {
        try base.type(try prepare(target).0, text: text)
    }
}
