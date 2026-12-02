import AppKit
import Foundation
import HostKit
import MacData
import MacInput

/// Cleanup executors for every `LedgerEntry.Undo` the Mac modules record. Each module that records a kind of
/// change supplies the code that reverses it; this file only routes undo kinds to them.
enum UndoSetup {
    static func register(on host: ActionHost) {
        registerData(host.undo)
        registerFocus(host.undo)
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

    static func registerFocus(_ registry: UndoRegistry) {
        registry.register(.restoreFocus) { undo, _ in
            guard case .restoreFocus(let pid, let window) = undo else { return }
            guard NSRunningApplication(processIdentifier: pid) != nil else { return }  // The user's app has quit since.
            let restored = await MainActor.run { FrontApp.bringBack(pid, window: window) }
            guard restored else { throw HostError(.commandFailed, "Could not bring pid \(pid) back to the front") }
        }
    }
}
