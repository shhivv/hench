import Carbon
import Foundation
import HostKit
import OSAKit

/// Maps OSA and Apple Event failures to `HostError`, keeping the OSA error number, message and source range.
enum ScriptErrors {
    enum Phase: String { case compile, run, send }

    /// An error from OSAKit's error dictionary.
    static func osa(_ info: NSDictionary?, phase: Phase, session: ScriptSession, naming: TermNaming) -> HostError {
        let info = info as? [String: Any] ?? [:]
        let number = (info[OSAScriptErrorNumberKey] as? NSNumber)?.intValue ?? (info[OSAScriptErrorNumberKey] as? String).flatMap { Int($0) } ?? -1
        let message = info[OSAScriptErrorMessageKey] as? String ?? info[OSAScriptErrorBriefMessageKey] as? String ?? "The script failed (\(number))"
        var details: [String: JSONValue] = ["number": .number(Double(number)), "message": .string(message), "phase": .string(phase.rawValue)]
        if let brief = info[OSAScriptErrorBriefMessageKey] as? String, brief != message { details["brief_message"] = .string(brief) }
        if let range = (info[OSAScriptErrorRangeKey] as? NSValue)?.rangeValue, range.location != NSNotFound {
            details["range"] = ["location": .number(Double(range.location)), "length": .number(Double(range.length))]
        }
        if let app = info[OSAScriptErrorAppNameKey] as? String { details["app"] = .string(app) }
        let converter = DescriptorConverter(naming: naming)
        if let object = info[OSAScriptErrorOffendingObjectKey] as? NSAppleEventDescriptor { details["offending_object"] = converter.json(object) }
        if let partial = info[OSAScriptErrorPartialResultKey] as? NSAppleEventDescriptor { details["partial_result"] = converter.json(partial) }
        if let expected = info[OSAScriptErrorExpectedTypeKey] as? NSAppleEventDescriptor { details["expected_type"] = converter.json(expected) }
        return error(number: number, message: phase == .compile ? "Syntax error: \(message)" : message, details: details, session: session)
    }

    /// The error in an event's reply, or nil when it succeeded.
    static func reply(_ reply: NSAppleEventDescriptor, session: ScriptSession, naming: TermNaming) -> HostError? {
        guard let number = reply.paramDescriptor(forKeyword: FourCC.errorNumber.rawValue)?.int32Value, number != 0 else { return nil }
        let message = reply.paramDescriptor(forKeyword: FourCC.errorString.rawValue)?.stringValue ?? defaultMessage(Int(number))
        var details: [String: JSONValue] = ["number": .number(Double(number)), "message": .string(message), "phase": .string(Phase.send.rawValue)]
        if let object = reply.paramDescriptor(forKeyword: FourCC.offendingObject.rawValue) {
            details["offending_object"] = DescriptorConverter(naming: naming).json(object)
        }
        return error(number: Int(number), message: message, details: details, session: session)
    }

    /// A failure to send at all, as NSAppleEventDescriptor.sendEvent reports it.
    static func send(_ error: Error, session: ScriptSession) -> HostError {
        let nsError = error as NSError
        let number = nsError.code
        let message = defaultMessage(number)
        return self.error(number: number, message: message,
                          details: ["number": .number(Double(number)), "message": .string(message), "phase": .string(Phase.send.rawValue)], session: session)
    }

    static func error(number: Int, message: String, details: [String: JSONValue], session: ScriptSession) -> HostError {
        if let refused = session.refused {
            return HostError(refused.code, refused.message, details: (refused.details ?? [:]).merging(details) { mine, _ in mine })
        }
        switch session.stopped {
        case .timedOut?: return HostError(.timeout, "The script did not finish within \(formatted(session.timeout)) s", details: details)
        case .cancelled?: return HostError(.cancelled, "Cancelled", details: details)
        case nil: break
        }
        switch number {
        case Int(errAEEventNotPermitted), Int(errAEEventWouldRequireUserConsent):
            return HostError(.consentRequired, message, details: details)
        case Int(procNotFound), Int(connectionInvalid), -10660:
            return HostError(.appNotRunning, message, details: details)
        case Int(errAETimeout):
            return HostError(.timeout, message, details: details)
        default:
            return HostError(.scriptError, message, details: details)
        }
    }

    static func defaultMessage(_ number: Int) -> String {
        switch number {
        case Int(errAEEventNotPermitted): return "Not allowed to send Apple Events to this app"
        case Int(errAEEventWouldRequireUserConsent): return "Sending Apple Events to this app needs the user's consent"
        case Int(procNotFound): return "The app is not running"
        case Int(connectionInvalid): return "The app quit while handling the event"
        case Int(errAETimeout): return "The app did not answer in time"
        case Int(errAENoUserInteraction): return "The app needed to ask the user, which the event did not allow"
        case -1728: return "The object does not exist (-1728)"
        case -1708: return "The app does not understand this command (-1708)"
        case -10000: return "The app could not handle the event (-10000)"
        default: return "Apple Event error \(number)"
        }
    }

    static func formatted(_ seconds: TimeInterval) -> String {
        seconds.rounded() == seconds ? String(Int(seconds)) : String(format: "%.1f", seconds)
    }
}
