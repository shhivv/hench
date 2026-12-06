import Carbon
import Foundation
import HostKit

/// Automation (Apple Events) consent for the host to control another app, as TCC records it for the
/// responsible app. Checks never prompt; only `request` may, for onboarding.
public enum AutomationConsent {
    /// What TCC says about the host sending events to an app.
    public enum Status: String, Codable, Sendable {
        case granted
        case denied
        /// Not decided yet: sending an event would show the system prompt.
        case wouldPrompt = "would_prompt"
        /// The app is not running, so its consent cannot be read.
        case notRunning = "not_running"
        case unknown
    }

    /// The consent for `target`, without prompting. Pass an event's class and id to check that event
    /// (some apps exempt a few events); the wildcard checks the app as a whole.
    ///
    /// Only a running app has an answer to read. Asked about one that isn't, macOS says procNotFound, or for some apps
    /// never answers at all (Spotify, on macOS 27), which kept Hench from opening: it reads these as it starts.
    public static func status(for target: AETarget, eventClass: FourCC = .wildcard, eventID: FourCC = .wildcard) -> Status {
        guard let pid = target.runningPID else { return .notRunning }
        return status(address: NSAppleEventDescriptor(processIdentifier: pid), eventClass: eventClass, eventID: eventID, ask: false)
    }

    /// Asks the user if the choice is not made yet (the system prompt names the host app), waiting off the
    /// calling thread for the answer. The app must be running; the host's Info.plist needs
    /// NSAppleEventsUsageDescription for the prompt to appear.
    public static func request(for target: AETarget, eventClass: FourCC = .wildcard, eventID: FourCC = .wildcard) async -> Status {
        guard let pid = target.runningPID else { return .notRunning }
        let address = SendableDescriptor(NSAppleEventDescriptor(processIdentifier: pid))
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: status(address: address.value, eventClass: eventClass, eventID: eventID, ask: true))
            }
        }
    }

    static func status(address: NSAppleEventDescriptor, eventClass: FourCC, eventID: FourCC, ask: Bool) -> Status {
        guard let desc = address.aeDesc else { return .unknown }
        let result = AEDeterminePermissionToAutomateTarget(desc, eventClass.rawValue, eventID.rawValue, ask)
        return status(osStatus: result)
    }

    static func status(osStatus: OSStatus) -> Status {
        switch osStatus {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .wouldPrompt
        case OSStatus(procNotFound): return .notRunning
        default:
            HostLog.logger("scripting").debug("Automation consent check returned \(osStatus, privacy: .public)")
            return .unknown
        }
    }

    /// The error for a status that blocks sending, or nil when events may be sent.
    public static func error(for status: Status, target: String, allowPrompt: Bool = false) -> HostError? {
        let details: [String: JSONValue] = ["target": .string(target), "consent": .string(status.rawValue)]
        switch status {
        case .granted, .unknown: return nil
        case .wouldPrompt where allowPrompt: return nil
        case .wouldPrompt:
            return HostError(.consentRequired, "Hench has not been allowed to control \(target) yet; allow it in onboarding or System Settings > Privacy & Security > Automation", details: details)
        case .denied:
            return HostError(.consentRequired, "Controlling \(target) is turned off in System Settings > Privacy & Security > Automation", details: details)
        case .notRunning:
            return HostError(.appNotRunning, "\(target) is not running", details: details)
        }
    }
}

/// A descriptor handed between threads. Descriptors are not mutated after they are built.
struct SendableDescriptor: @unchecked Sendable {
    let value: NSAppleEventDescriptor
    init(_ value: NSAppleEventDescriptor) { self.value = value }
}
