import Foundation
import os

/// The host's diagnostic log (unified logging, subsystem com.hench.sdk). Never log secrets or
/// screen contents here: the audit log and traces have their own redaction.
public enum HostLog {
    public static func logger(_ category: String) -> Logger {
        Logger(subsystem: "com.hench.sdk", category: category)
    }
}
