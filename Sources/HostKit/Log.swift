import Foundation
import os

/// The host's diagnostic log (unified logging, subsystem com.thirdhand.host). Never log secrets or
/// screen contents here: the audit log and traces have their own redaction.
public enum HostLog {
    public static func logger(_ category: String) -> Logger {
        Logger(subsystem: "com.thirdhand.host", category: category)
    }
}
