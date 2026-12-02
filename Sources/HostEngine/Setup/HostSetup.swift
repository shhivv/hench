import Foundation
import HostKit
import MacDisplay
import MacScripting

/// Wires the Mac modules into a host: operations, checks and undo executors. The app and `thirdhand-host`
/// call `install` once, before `ActionHost.start()`.
public enum HostSetup {
    public static func install(on host: ActionHost) {
        SystemOperations.register(on: host)
        DriverOperations.register(on: host)
        DataOperations.register(on: host)
        ScriptingOperations.register(on: host)
        UndoSetup.register(on: host)
    }

    /// Startup work for the main thread, before the host serves: scripting additions must first load there, or
    /// they hang when scripts run on background threads (macOS 27). Also loads Vision's text models in the
    /// background, so the first text read does not wait for them.
    @MainActor public static func prepareMainThread() {
        OSAWarmup.prepare()
        DispatchQueue.global(qos: .utility).async { OCR.prewarm() }
    }
}
