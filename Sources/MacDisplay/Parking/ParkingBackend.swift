import HostKit

/// One of an app's windows as parking sees it.
public struct ParkableWindow: Hashable, Sendable {
    public var windowID: UInt32
    public var title: String
    /// Global frame as accessibility reports it (a minimized window keeps the frame it will come back to).
    public var frame: Rect?
    public var minimized: Bool

    public init(windowID: UInt32, title: String = "", frame: Rect?, minimized: Bool) {
        self.windowID = windowID; self.title = title; self.frame = frame; self.minimized = minimized
    }
}

/// What parking does to an app and its windows. `AXParkingBackend` does it through accessibility and
/// NSRunningApplication; tests substitute a fake.
public protocol ParkingBackend: Sendable {
    /// The app's windows, minimized ones and a hidden app's included.
    func windows(pid: Int32) throws -> [ParkableWindow]
    func isHidden(pid: Int32) -> Bool
    /// Hides or unhides the app without activating it.
    func setHidden(pid: Int32, _ hidden: Bool) throws
    @discardableResult func move(pid: Int32, windowID: UInt32, to origin: Point) -> Bool
    @discardableResult func resize(pid: Int32, windowID: UInt32, width: Double, height: Double) -> Bool
    /// Minimizes or unminimizes the window without activating the app.
    @discardableResult func setMinimized(pid: Int32, windowID: UInt32, _ minimized: Bool) -> Bool
    func isMinimized(pid: Int32, windowID: UInt32) -> Bool
    /// The window's frame while the window server shows it on a display; nil while it does not.
    func onScreenFrame(windowID: UInt32) -> Rect?
    func isRunning(pid: Int32) -> Bool
}

/// Where parked windows go. `VirtualDisplay` is one; tests substitute a fake.
public protocol ParkingDisplay: Sendable {
    /// Bounds of the display, created if needed. Every `acquire` needs one `release`.
    func acquireBounds() throws -> Rect
    func release()
}

extension VirtualDisplay: ParkingDisplay {
    public func acquireBounds() throws -> Rect { try acquire().bounds }
}

/// Which windows a park moves (arc-cua's `WindowParking.park`). A hidden app shows all its open windows when
/// unhidden, so all of them move; otherwise one minimized window comes back: the wanted one, else the first.
struct ParkingPlan: Equatable {
    var moving: [ParkableWindow]
    /// The minimized window to bring back, when one is.
    var unminimize: ParkableWindow?

    static func choose(windows: [ParkableWindow], hidden: Bool, wanted: UInt32?) -> ParkingPlan {
        let open = hidden ? windows.filter { !$0.minimized } : []
        var minimized = windows.filter(\.minimized)
        if let wanted, let index = minimized.firstIndex(where: { $0.windowID == wanted }) {
            minimized.insert(minimized.remove(at: index), at: 0)
        }
        let unminimize = open.isEmpty ? minimized.first : nil
        return ParkingPlan(moving: open.isEmpty ? unminimize.map { [$0] } ?? [] : open, unminimize: unminimize)
    }
}
