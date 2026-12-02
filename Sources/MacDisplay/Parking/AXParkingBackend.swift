import AppKit
import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// Parking through accessibility (window frames, minimizing) and NSRunningApplication (hiding), none of which
/// activates the app.
public struct AXParkingBackend: ParkingBackend {
    public init() {}

    public func windows(pid: Int32) throws -> [ParkableWindow] {
        guard isRunning(pid: pid) else { throw HostError(.appNotRunning, "No app is running with process ID \(pid)") }
        guard AXIsProcessTrusted() else { throw HostError(.permissionDenied, "Accessibility is not granted to the host") }
        return AppWindows.application(pid).elements(kAXWindowsAttribute).compactMap { window in
            guard let id = AppWindows.windowID(of: window, pid: pid) else { return nil }
            let values = window.values([kAXTitleAttribute, kAXMinimizedAttribute, kAXPositionAttribute, kAXSizeAttribute])
            return ParkableWindow(
                windowID: id, title: AXElement.string(values[kAXTitleAttribute]) ?? "",
                frame: AXElement.rect(position: values[kAXPositionAttribute], size: values[kAXSizeAttribute]),
                minimized: AXElement.bool(values[kAXMinimizedAttribute]) ?? false
            )
        }
    }

    public func isHidden(pid: Int32) -> Bool {
        AppWindows.application(pid).bool(kAXHiddenAttribute) ?? RunningApps.app(pid)?.isHidden ?? false
    }

    public func setHidden(pid: Int32, _ hidden: Bool) throws {
        guard let app = RunningApps.app(pid), !app.isTerminated else {
            throw HostError(.appNotRunning, "No app is running with process ID \(pid)")
        }
        if hidden ? app.hide() : app.unhide() { return }
        // NSRunningApplication declines when it thinks the app is already in that state; accessibility does not.
        do {
            try AppWindows.application(pid).set(kAXHiddenAttribute, to: hidden ? kCFBooleanTrue : kCFBooleanFalse)
        } catch let failure as AXFailure {
            throw failure.hostError
        }
    }

    public func move(pid: Int32, windowID: UInt32, to origin: Point) -> Bool {
        guard let window = AppWindows.axWindow(pid: pid, windowID: windowID),
              let value = AXElement.axValue(CGPoint(x: origin.x, y: origin.y)) else { return false }
        return (try? window.set(kAXPositionAttribute, to: value)) != nil
    }

    public func resize(pid: Int32, windowID: UInt32, width: Double, height: Double) -> Bool {
        guard let window = AppWindows.axWindow(pid: pid, windowID: windowID),
              let value = AXElement.axValue(CGSize(width: width, height: height)) else { return false }
        return (try? window.set(kAXSizeAttribute, to: value)) != nil
    }

    public func setMinimized(pid: Int32, windowID: UInt32, _ minimized: Bool) -> Bool {
        guard let window = AppWindows.axWindow(pid: pid, windowID: windowID) else { return false }
        return (try? window.set(kAXMinimizedAttribute, to: minimized ? kCFBooleanTrue : kCFBooleanFalse)) != nil
    }

    public func isMinimized(pid: Int32, windowID: UInt32) -> Bool {
        AppWindows.axWindow(pid: pid, windowID: windowID)?.bool(kAXMinimizedAttribute) ?? false
    }

    public func onScreenFrame(windowID: UInt32) -> Rect? {
        guard let info = WindowServer.window(windowID), info.onScreen else { return nil }
        return info.bounds
    }

    public func isRunning(pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
