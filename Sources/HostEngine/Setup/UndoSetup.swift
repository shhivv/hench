import AppKit
import Foundation
import HostKit
import MacAX
import MacData
import MacDisplay
import MacInput
import MacSystem

/// Cleanup executors for every `LedgerEntry.Undo` the Mac modules record. Each module that records a kind of
/// change supplies the code that reverses it; this file only routes undo kinds to them.
enum UndoSetup {
    static func register(on host: ActionHost) {
        registerData(host.undo)
        registerFocus(host.undo)
        registerWindows(host.undo)
        ScriptingOperations.registerUndo(host.undo)
    }

    static func registerData(_ registry: UndoRegistry) {
        let data = DataUndo()
        let run: @Sendable (LedgerEntry.Undo, LedgerEntry) async throws -> Void = { undo, _ in
            let outcome = try await data.run(undo)
            guard outcome.done else { throw HostError(.commandFailed, outcome.detail) }
        }
        let keys: [UndoKey] = [.quitApp, .hideApp, .deleteFile, .restoreFile, .moveFile, .restoreDefault, .terminateProcess, .removeCalendarItem,
                               .custom(FileOps.removeEmptyDirectoryUndo), .custom(AppLifecycle.unhideAppUndo)]
        for key in keys { registry.register(key, run) }

        // Paste (MacInput) and clipboard writes (MacData) each save the clipboard before changing it, in their
        // own archive formats; restore whichever this archive is.
        registry.register(.restoreClipboard) { undo, _ in
            guard case .restoreClipboard(let path) = undo else { return }
            guard FileManager.default.fileExists(atPath: path) else { return }  // Already restored.
            if (try? MacData.ClipboardArchive.load(from: URL(fileURLWithPath: path))) != nil {
                let outcome = try await data.run(undo)
                guard outcome.done else { throw HostError(.commandFailed, outcome.detail) }
            } else {
                try MacInput.ClipboardArchive.restoreArchive(at: path)
            }
        }
    }

    /// Parked windows, window geometry, windows opened for a document, and accessibility switched on in Chromium apps.
    static func registerWindows(_ registry: UndoRegistry) {
        let display: @Sendable (LedgerEntry.Undo, LedgerEntry) async throws -> Void = { undo, _ in
            guard try await Blocking.run({ try DisplayUndo.perform(undo) }) else {
                throw HostError(.commandFailed, "MacDisplay does not undo \(undo.key.rawValue)")
            }
        }
        let keys: [UndoKey] = [.unpark, .moveWindow, .minimizeWindow, .custom(WindowGeometry.unminimizeUndo), .custom(WindowGeometry.raiseUndo)]
        for key in keys { registry.register(key, display) }

        registry.register(.closeWindow) { undo, _ in
            guard case .closeWindow(let pid, let windowID, let title) = undo else { return }
            guard let windowID else { throw HostError(.commandFailed, "The window \"\(title)\" was recorded without its id") }
            guard RunningApps.app(pid) != nil, WindowServer.window(windowID) != nil else { return }  // Already closed.
            _ = try await Blocking.run { try WindowGeometry().close(pid: pid, windowID: windowID) }
        }

        registry.register(.disableAccessibility) { undo, _ in
            guard case .disableAccessibility(let pid, let attribute) = undo else { return }
            try await Blocking.run { try AXApp.disableAccessibility(pid: pid, attribute: attribute) }
        }
    }

    static func registerFocus(_ registry: UndoRegistry) {
        registry.register(.restoreFocus) { undo, _ in
            guard case .restoreFocus(let pid, let window) = undo else { return }
            guard NSRunningApplication(processIdentifier: pid) != nil else { return }  // The user's app has quit since.
            let restored = await MainActor.run { FrontApp.bringBack(pid, window: window) }
            guard restored else { throw HostError(.commandFailed, "Could not bring pid \(pid) back to the front") }
        }
    }
}
