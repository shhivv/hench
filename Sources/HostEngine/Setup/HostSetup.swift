import AppKit
import Foundation
import HostKit
import MacSystem
import MacDisplay
import MacScripting

/// Wires the Mac modules into a host: operations, checks and undo executors. The app and `hench-sdk`
/// call `install` once, before `ActionHost.start()`.
public enum HostSetup {
    public static func install(on host: ActionHost) {
        SystemOperations.register(on: host)
        DriverOperations.register(on: host)
        DataOperations.register(on: host)
        ScriptingOperations.register(on: host)
        EmailOperations.register(host.operations, mail: MailApp())
        MusicOperations.register(host.operations)
        PlacesOperations.register(host.operations)
        UndoSetup.register(on: host)
        MacChecks.register(on: host)
        // What cleanup puts back: the app and window the user had in front. The clipboard is not read here (macOS
        // asks the user before an app reads it); steps that change it save it first and restore it themselves.
        host.startState = {
            guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return (nil, nil, nil) }
            return (front, WindowServer.windows(of: front).first?.windowID, nil)
        }
    }

    /// Startup work for the main thread, before the host serves: scripting additions must first load there, or
    /// they hang when scripts run on background threads (macOS 27). Also loads Vision's text models in the
    /// background, so the first text read does not wait for them.
    @MainActor public static func prepareMainThread() {
        OSAWarmup.prepare()
        DispatchQueue.global(qos: .utility).async { OCR.prewarm() }
    }
}
