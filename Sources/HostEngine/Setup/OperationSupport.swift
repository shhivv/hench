import Foundation
import HostKit
import MacSystem

/// Small helpers shared by the operation registrations.
enum Support {
    static func encode<T: Encodable>(_ value: T) throws -> JSONValue { try JSONValue.encode(value) }

    /// The running app an operation targets: `pid`, or `app` as a name or bundle id.
    static func runningApp(_ args: Arguments) throws -> AppInfo {
        if let pid = try args.optionalInt("pid") {
            guard let app = RunningApps.info(Int32(pid)) else { throw HostError(.appNotRunning, "No running app has pid \(pid)") }
            return app
        }
        guard let name = try args.optionalString("app") else { throw HostError.invalidArguments("Give pid or app") }
        guard let app = RunningApps.find(name) else { throw HostError(.appNotRunning, "\(name) is not running") }
        return app
    }

    static func target(_ app: AppInfo, windowID: UInt32? = nil) -> PolicyTarget {
        PolicyTarget(bundleID: app.bundleID, pid: app.pid, name: app.name, windowID: windowID)
    }

    /// An ISO 8601 date or date-time; a bare date is local midnight.
    static func date(_ text: String, key: String) throws -> Date {
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: text) { return date }
        full.formatOptions = [.withInternetDateTime]
        if let date = full.date(from: text) { return date }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            local.dateFormat = format
            if let date = local.date(from: text) { return date }
        }
        throw HostError.invalidArguments("\(key) must be an ISO 8601 date, such as 2026-12-02 or 2026-12-02T15:00:00+01:00")
    }

    static func seconds(_ args: Arguments, _ key: String, default fallback: Double) throws -> Duration {
        .milliseconds(Int64(((try args.optionalDouble(key)) ?? fallback) * 1000))
    }
}
