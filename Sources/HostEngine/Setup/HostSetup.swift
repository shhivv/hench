import Foundation
import HostKit

/// Wires the Mac modules into a host: operations, checks and undo executors. The app and `thirdhand-host`
/// call `install` once, before `ActionHost.start()`.
public enum HostSetup {
    public static func install(on host: ActionHost) {
        SystemOperations.register(on: host)
        DriverOperations.register(on: host)
        DataOperations.register(on: host)
        UndoSetup.register(on: host)
    }
}
