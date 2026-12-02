import Foundation
import HostKit

/// Names each `LedgerEntry.Undo` case, so executors can be registered per case.
public struct UndoKey: RawRepresentable, Hashable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public static let quitApp: UndoKey = "quit_app"
    public static let hideApp: UndoKey = "hide_app"
    public static let closeWindow: UndoKey = "close_window"
    public static let unpark: UndoKey = "unpark"
    public static let moveWindow: UndoKey = "move_window"
    public static let minimizeWindow: UndoKey = "minimize_window"
    public static let deleteFile: UndoKey = "delete_file"
    public static let restoreFile: UndoKey = "restore_file"
    public static let moveFile: UndoKey = "move_file"
    public static let restoreDefault: UndoKey = "restore_default"
    public static let restoreClipboard: UndoKey = "restore_clipboard"
    public static let restoreFocus: UndoKey = "restore_focus"
    public static let terminateProcess: UndoKey = "terminate_process"
    public static let removeCalendarItem: UndoKey = "remove_calendar_item"
    public static let closeTab: UndoKey = "close_tab"
    public static let disableAccessibility: UndoKey = "disable_accessibility"

    /// The key for a module-specific `.custom(kind:)` undo.
    public static func custom(_ kind: String) -> UndoKey { UndoKey(rawValue: "custom:\(kind)") }
}

public extension LedgerEntry.Undo {
    /// The registry key for this case.
    var key: UndoKey {
        switch self {
        case .quitApp: return .quitApp
        case .hideApp: return .hideApp
        case .closeWindow: return .closeWindow
        case .unpark: return .unpark
        case .moveWindow: return .moveWindow
        case .minimizeWindow: return .minimizeWindow
        case .deleteFile: return .deleteFile
        case .restoreFile: return .restoreFile
        case .moveFile: return .moveFile
        case .restoreDefault: return .restoreDefault
        case .restoreClipboard: return .restoreClipboard
        case .restoreFocus: return .restoreFocus
        case .terminateProcess: return .terminateProcess
        case .removeCalendarItem: return .removeCalendarItem
        case .closeTab: return .closeTab
        case .disableAccessibility: return .disableAccessibility
        case .custom(let kind, _): return .custom(kind)
        }
    }

    /// Putting back a window parked out of sight: always part of cleanup, whatever the mode, since a window left on
    /// the virtual display is lost to the user. Every one is undone (unlike focus, where only the first counts).
    var putsBackHiddenWindow: Bool {
        if case .unpark = self { return true }
        return false
    }

    /// Restoring the user's focus or clipboard: always part of cleanup, whatever the mode.
    var restoresUserState: Bool {
        switch self {
        case .restoreFocus, .restoreClipboard: return true
        default: return false
        }
    }
}

/// Reverses one kind of change. The integrator supplies these from the Mac modules.
public protocol UndoExecutor: Sendable {
    func undo(_ undo: LedgerEntry.Undo, for entry: LedgerEntry) async throws
}

/// An undo executor from a closure.
public struct UndoClosure: UndoExecutor {
    let body: @Sendable (LedgerEntry.Undo, LedgerEntry) async throws -> Void
    /// Wrap a closure as an undo executor.
    public init(_ body: @escaping @Sendable (LedgerEntry.Undo, LedgerEntry) async throws -> Void) { self.body = body }
    public func undo(_ undo: LedgerEntry.Undo, for entry: LedgerEntry) async throws { try await body(undo, entry) }
}

/// Which executor reverses each undo case. Registered once at startup; read by every cleanup.
public final class UndoRegistry: @unchecked Sendable {
    private let executors = Locked<[UndoKey: UndoExecutor]>([:])

    public init() {}

    /// Register (or replace) the executor for one undo case.
    public func register(_ key: UndoKey, _ executor: UndoExecutor) {
        executors.withLock { $0[key] = executor }
    }

    /// Register a closure for one undo case.
    public func register(_ key: UndoKey, _ body: @escaping @Sendable (LedgerEntry.Undo, LedgerEntry) async throws -> Void) {
        register(key, UndoClosure(body))
    }

    /// The executor for an undo, or nil when none is registered.
    public func executor(for undo: LedgerEntry.Undo) -> UndoExecutor? {
        executors.withLock { $0[undo.key] }
    }

    /// Every registered key, for `status`.
    public var registeredKeys: [UndoKey] {
        executors.withLock { $0.keys.sorted { $0.rawValue < $1.rawValue } }
    }
}
