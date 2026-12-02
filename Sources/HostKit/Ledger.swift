import Foundation

/// What a run changed on the Mac, recorded as it happens so the host can clean up and undo.
/// Every module that changes something reports it to a `LedgerRecorder`.
public struct LedgerEntry: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case appLaunched = "app_launched"
        case appActivated = "app_activated"
        case appUnhidden = "app_unhidden"
        case windowOpened = "window_opened"
        case windowParked = "window_parked"
        case windowMoved = "window_moved"
        case windowUnminimized = "window_unminimized"
        case tabOpened = "tab_opened"
        case documentOpened = "document_opened"
        case fileCreated = "file_created"
        case fileModified = "file_modified"
        case fileMoved = "file_moved"
        case fileTrashed = "file_trashed"
        case directoryCreated = "directory_created"
        case defaultsWritten = "defaults_written"
        case clipboardChanged = "clipboard_changed"
        case focusChanged = "focus_changed"
        case processSpawned = "process_spawned"
        case eventCreated = "event_created"
        case reminderCreated = "reminder_created"
        case contactChanged = "contact_changed"
        case scriptRun = "script_run"
        case shortcutRun = "shortcut_run"
        case urlOpened = "url_opened"
        case accessibilityEnabled = "accessibility_enabled"
        case other
    }

    /// How to reverse an entry. The engine's cleanup runs these, newest first.
    public enum Undo: Codable, Hashable, Sendable {
        /// Quit an app the run launched (gracefully, then not).
        case quitApp(pid: Int32, bundleID: String?)
        /// Hide an app the run unhid or activated.
        case hideApp(pid: Int32)
        /// Close a window the run opened, without saving.
        case closeWindow(pid: Int32, windowID: UInt32?, title: String)
        /// Put a parked window back where it was (minimized or hidden again).
        case unpark(pid: Int32, windowID: UInt32)
        /// Move a window back.
        case moveWindow(pid: Int32, windowID: UInt32, to: Rect)
        case minimizeWindow(pid: Int32, windowID: UInt32)
        /// Delete a file the run created.
        case deleteFile(path: String)
        /// Restore a file's earlier contents from a backup the host made.
        case restoreFile(path: String, backup: String)
        /// Move a file back to where it was.
        case moveFile(from: String, to: String)
        /// Put back a defaults value; `oldValue` nil means the key did not exist.
        case restoreDefault(domain: String, key: String, oldValue: JSONValue?)
        /// Put back the clipboard from an archive the host saved.
        case restoreClipboard(archive: String)
        /// Bring the user's app and window back to the front.
        case restoreFocus(pid: Int32, windowID: UInt32?)
        case terminateProcess(pid: Int32)
        case removeCalendarItem(identifier: String)
        case closeTab(app: String, identifier: String)
        /// Turn an app's accessibility switch (AXManualAccessibility, AXEnhancedUserInterface) back off.
        case disableAccessibility(pid: Int32, attribute: String)
        /// A module-specific undo, run by whoever registered `kind`.
        case custom(kind: String, arguments: [String: JSONValue])
    }

    public var id: String
    public var kind: Kind
    public var atMs: Int64
    /// What changed: path, bundle id, window title, defaults key…
    public var subject: [String: JSONValue]
    /// nil when the change cannot be reversed (an email sent).
    public var undo: Undo?
    /// Undo this entry at the end of the run unless told to keep it. Apps the run opened and windows it
    /// parked are cleaned up; a file the task was asked to write is not.
    public var cleanupByDefault: Bool
    /// The task or session the entry belongs to.
    public var taskID: String?

    public init(
        id: String = UUID().uuidString, kind: Kind, atMs: Int64 = HostClock.epochMs(), subject: [String: JSONValue],
        undo: Undo?, cleanupByDefault: Bool, taskID: String? = nil
    ) {
        self.id = id; self.kind = kind; self.atMs = atMs; self.subject = subject; self.undo = undo
        self.cleanupByDefault = cleanupByDefault; self.taskID = taskID
    }

    public var reversible: Bool { undo != nil }
}

/// Where modules report what they changed. The engine's ledger implements it.
public protocol LedgerRecorder: Sendable {
    func record(_ entry: LedgerEntry)
}

/// A recorder that keeps nothing, for callers outside a task.
public struct NoLedger: LedgerRecorder {
    public init() {}
    public func record(_ entry: LedgerEntry) {}
}
