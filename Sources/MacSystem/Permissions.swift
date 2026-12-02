import ApplicationServices
import CoreGraphics
import Foundation
import HostKit

/// The privacy permissions the host relies on, as granted to this process (or the app responsible for it).
/// Checks never prompt: the host reports what is missing and degrades instead.
public struct PermissionsReport: Codable, Hashable, Sendable {
    public var accessibility: Bool
    public var screenRecording: Bool
    /// Listening to input events: the kill switch's view of the user's own keyboard and mouse.
    public var inputMonitoring: Bool
    /// Posting input events.
    public var postEvents: Bool

    public static func current() -> PermissionsReport {
        PermissionsReport(
            accessibility: AXIsProcessTrusted(),
            screenRecording: CGPreflightScreenCaptureAccess(),
            inputMonitoring: CGPreflightListenEventAccess(),
            postEvents: CGPreflightPostEventAccess()
        )
    }

    public var json: JSONValue {
        ["accessibility": .bool(accessibility), "screen_recording": .bool(screenRecording),
         "input_monitoring": .bool(inputMonitoring), "post_events": .bool(postEvents)]
    }
}
