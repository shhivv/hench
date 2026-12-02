import ApplicationServices
import Foundation
import HostKit
import MacSystem

extension HostError.Code {
    /// Closing a window asked a question first (a sheet such as "Save changes?"); the window is still open.
    public static let closeBlocked: HostError.Code = "close_blocked"
}

/// Moves, sizes, raises, minimizes, unminimizes and closes windows through accessibility, without activating
/// their app. Each change comes back as ledger entries (none when nothing changed) with an undo where one exists.
public struct WindowGeometry: Sendable {
    /// `LedgerEntry.Undo.custom` kinds this type runs in `undo`.
    public static let unminimizeUndo = "display.unminimize_window"
    public static let raiseUndo = "display.raise_window"

    public init() {}

    /// The window's global frame, as accessibility reports it.
    public func frame(pid: Int32, windowID: UInt32) throws -> Rect {
        guard let frame = try window(pid: pid, windowID: windowID).frame else {
            throw HostError(.targetUnavailable, "Window \(windowID) reports no frame")
        }
        return frame
    }

    /// Moves the window's top-left corner to a global point.
    public func move(pid: Int32, windowID: UInt32, to origin: Point) throws -> [LedgerEntry] {
        let before = try frame(pid: pid, windowID: windowID)
        return try setFrame(pid: pid, windowID: windowID, to: Rect(x: origin.x, y: origin.y, width: before.width, height: before.height))
    }

    /// Resizes the window, keeping its top-left corner.
    public func resize(pid: Int32, windowID: UInt32, width: Double, height: Double) throws -> [LedgerEntry] {
        let before = try frame(pid: pid, windowID: windowID)
        return try setFrame(pid: pid, windowID: windowID, to: Rect(x: before.x, y: before.y, width: width, height: height))
    }

    /// Gives the window a global frame. The app may adjust it (a minimum size, the menu bar); the entry records
    /// the frame it took.
    public func setFrame(pid: Int32, windowID: UInt32, to frame: Rect) throws -> [LedgerEntry] {
        let window = try self.window(pid: pid, windowID: windowID)
        guard let before = window.frame else { throw HostError(.targetUnavailable, "Window \(windowID) reports no frame") }
        if AppWindows.sameFrame(before, frame) { return [] }
        // Position, size, then position again: a size the app clamps against the screen edge can shift it.
        if before.x != frame.x || before.y != frame.y { try set(window, kAXPositionAttribute, AXElement.axValue(CGPoint(x: frame.x, y: frame.y))) }
        if before.width != frame.width || before.height != frame.height {
            try set(window, kAXSizeAttribute, AXElement.axValue(CGSize(width: frame.width, height: frame.height)))
            if let now = window.frame, now.x != frame.x || now.y != frame.y {
                try set(window, kAXPositionAttribute, AXElement.axValue(CGPoint(x: frame.x, y: frame.y)))
            }
        }
        let after = window.frame ?? frame
        return [entry(.windowMoved, pid, windowID, window, ["from": json(before), "to": json(after)],
                      undo: .moveWindow(pid: pid, windowID: windowID, to: before), cleanup: true)]
    }

    /// Brings the window to the front of its app's windows without activating the app.
    public func raise(pid: Int32, windowID: UInt32) throws -> [LedgerEntry] {
        let window = try self.window(pid: pid, windowID: windowID)
        let previous = WindowServer.windows(of: pid).first { $0.onScreen }?.windowID
        if previous == windowID { return [] }
        try perform(window, kAXRaiseAction)
        let undo = previous.map { LedgerEntry.Undo.custom(kind: Self.raiseUndo, arguments: ["pid": .number(Double(pid)), "window_id": .number(Double($0))]) }
        return [entry(.other, pid, windowID, window, ["change": "raised", "previous_window_id": previous.map { .number(Double($0)) } ?? .null],
                      undo: undo, cleanup: false)]
    }

    /// Minimizes the window to the Dock.
    public func minimize(pid: Int32, windowID: UInt32) throws -> [LedgerEntry] {
        let window = try self.window(pid: pid, windowID: windowID)
        if window.bool(kAXMinimizedAttribute) == true { return [] }
        try set(window, kAXMinimizedAttribute, kCFBooleanTrue)
        try wait(for: "minimize", windowID) { window.bool(kAXMinimizedAttribute) == true }
        return [entry(.other, pid, windowID, window, ["change": "minimized"],
                      undo: .custom(kind: Self.unminimizeUndo, arguments: ["pid": .number(Double(pid)), "window_id": .number(Double(windowID))]),
                      cleanup: true)]
    }

    /// Brings the window back from the Dock without activating the app.
    public func unminimize(pid: Int32, windowID: UInt32) throws -> [LedgerEntry] {
        let window = try self.window(pid: pid, windowID: windowID)
        if window.bool(kAXMinimizedAttribute) != true { return [] }
        try set(window, kAXMinimizedAttribute, kCFBooleanFalse)
        try wait(for: "unminimize", windowID) { window.bool(kAXMinimizedAttribute) == false }
        return [entry(.windowUnminimized, pid, windowID, window, [:], undo: .minimizeWindow(pid: pid, windowID: windowID), cleanup: true)]
    }

    /// Presses the window's close button. Throws `close_blocked` when the app asks a question instead
    /// (unsaved changes); a closed window cannot be reopened, so the entry has no undo.
    public func close(pid: Int32, windowID: UInt32) throws -> [LedgerEntry] {
        let window = try self.window(pid: pid, windowID: windowID)
        guard let button = window.element(kAXCloseButtonAttribute) else {
            throw HostError(.unsupportedAction, "Window \(windowID) has no close button")
        }
        let subject = entry(.other, pid, windowID, window, ["change": "closed"], undo: nil, cleanup: false)
        try perform(button, kAXPressAction)
        let closed = Poll.until(timeout: 1) { WindowServer.window(windowID) == nil || AppWindows.axWindow(pid: pid, windowID: windowID) == nil }
        if closed { return [subject] }
        if window.children.contains(where: { $0.role == "AXSheet" }) {
            throw HostError(.closeBlocked, "Closing window \(windowID) asked a question first (unsaved changes?); it is still open",
                            details: ["pid": .number(Double(pid)), "window_id": .number(Double(windowID))])
        }
        throw HostError(.timeout, "Window \(windowID) did not close")
    }

    /// Runs an undo this type made (or `.moveWindow` and `.minimizeWindow`); false for any other undo.
    public func undo(_ undo: LedgerEntry.Undo) throws -> Bool {
        switch undo {
        case .moveWindow(let pid, let windowID, let frame):
            _ = try setFrame(pid: pid, windowID: windowID, to: frame)
        case .minimizeWindow(let pid, let windowID):
            _ = try minimize(pid: pid, windowID: windowID)
        case .custom(let kind, let arguments) where kind == Self.unminimizeUndo || kind == Self.raiseUndo:
            guard let pid = arguments["pid"]?.intValue, let windowID = arguments["window_id"]?.intValue else {
                throw HostError.invalidArguments("\(kind) needs pid and window_id")
            }
            _ = kind == Self.raiseUndo ? try raise(pid: Int32(pid), windowID: UInt32(windowID)) : try unminimize(pid: Int32(pid), windowID: UInt32(windowID))
        default:
            return false
        }
        return true
    }

    // MARK: Internals

    func window(pid: Int32, windowID: UInt32) throws -> AXElement {
        guard kill(pid, 0) == 0 || errno == EPERM else { throw HostError(.appNotRunning, "No app is running with process ID \(pid)") }
        guard AXIsProcessTrusted() else { throw HostError(.permissionDenied, "Accessibility is not granted to the host") }
        if let window = AppWindows.axWindow(pid: pid, windowID: windowID) { return window }
        throw HostError(.windowNotFound, "Process \(pid) has no window \(windowID)", details: ["pid": .number(Double(pid)), "window_id": .number(Double(windowID))])
    }

    private func set(_ element: AXElement, _ attribute: String, _ value: CFTypeRef?) throws {
        guard let value else { throw HostError(.internalError, "Could not encode \(attribute)") }
        do { try element.set(attribute, to: value) } catch let failure as AXFailure { throw failure.hostError }
    }

    private func perform(_ element: AXElement, _ action: String) throws {
        do { try element.perform(action) } catch let failure as AXFailure { throw failure.hostError }
    }

    /// The minimize animation takes a moment and posts no notification to this process that says it ended.
    private func wait(for change: String, _ windowID: UInt32, _ done: () -> Bool) throws {
        guard Poll.until(timeout: 2, done) else { throw HostError(.timeout, "Window \(windowID) did not \(change)") }
    }

    private func entry(_ kind: LedgerEntry.Kind, _ pid: Int32, _ windowID: UInt32, _ window: AXElement, _ extra: [String: JSONValue],
                       undo: LedgerEntry.Undo?, cleanup: Bool) -> LedgerEntry {
        var subject: [String: JSONValue] = ["pid": .number(Double(pid)), "window_id": .number(Double(windowID)), "title": .string(window.title ?? "")]
        subject.merge(extra) { _, new in new }
        return LedgerEntry(kind: kind, subject: subject, undo: undo, cleanupByDefault: cleanup)
    }

    private func json(_ rect: Rect) -> JSONValue { (try? JSONValue.encode(rect)) ?? .null }
}
