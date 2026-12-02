import AppKit
import Foundation
import HostKit
import MacSystem

/// Which app receives Apple Events. Several instances of one app can run at once, so the host
/// targets the instance it means by pid wherever it can.
public enum AETarget: Hashable, Sendable, Codable, CustomStringConvertible {
    /// Whichever instance of the app the system picks.
    case bundleID(String)
    /// One running process.
    case pid(Int32)
    /// System Events, the faceless helper behind UI scripting and disk, folder and process queries.
    case systemEvents

    public static let systemEventsBundleID = "com.apple.systemevents"

    /// The address descriptor events carry.
    public var descriptor: NSAppleEventDescriptor {
        switch self {
        case .bundleID(let id): return NSAppleEventDescriptor(bundleIdentifier: id)
        case .pid(let pid): return NSAppleEventDescriptor(processIdentifier: pid)
        case .systemEvents: return NSAppleEventDescriptor(bundleIdentifier: AETarget.systemEventsBundleID)
        }
    }

    /// The bundle id, looked up from the process for a pid.
    public var bundleID: String? {
        switch self {
        case .bundleID(let id): return id
        case .pid(let pid): return RunningApps.app(pid)?.bundleIdentifier
        case .systemEvents: return AETarget.systemEventsBundleID
        }
    }

    /// The running process events would reach, if any: the pid itself, or the first instance of the bundle.
    public var runningPID: Int32? {
        switch self {
        case .pid(let pid): return RunningApps.app(pid).map { _ in pid }
        case .bundleID, .systemEvents: return bundleID.flatMap { RunningApps.running(bundleID: $0).first?.processIdentifier }
        }
    }

    public var description: String {
        switch self {
        case .bundleID(let id): return id
        case .pid(let pid): return "pid \(pid)"
        case .systemEvents: return "System Events"
        }
    }

    /// The target as tool arguments name it.
    public var json: JSONValue {
        switch self {
        case .bundleID(let id): return ["bundle_id": .string(id)]
        case .pid(let pid): return ["pid": .number(Double(pid))]
        case .systemEvents: return ["bundle_id": .string(AETarget.systemEventsBundleID)]
        }
    }

    /// From tool arguments: `pid`, `bundle_id`, or `app` ("system events", a bundle id or an app name).
    public init(arguments: Arguments) throws {
        if let pid = try arguments.optionalInt("pid") {
            guard let pid = Int32(exactly: pid) else { throw HostError.invalidArguments("pid is out of range") }
            self = .pid(pid)
        } else if let id = try arguments.optionalString("bundle_id") {
            self = .bundleID(id)
        } else if let app = try arguments.optionalString("app") {
            if app.caseInsensitiveCompare("system events") == .orderedSame { self = .systemEvents; return }
            guard let found = RunningApps.find(app) else {
                throw HostError(.appNotRunning, "\(app) is not running", details: ["app": .string(app)])
            }
            self = .pid(found.pid)
        } else {
            throw HostError.invalidArguments("Give pid, bundle_id or app")
        }
    }
}
