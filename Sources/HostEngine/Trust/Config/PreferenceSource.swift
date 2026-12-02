import CoreFoundation
import Foundation
import HostKit

/// Where preference values come from: CFPreferences in the app, a fixed dictionary in tests.
public protocol PreferenceSource: Sendable {
    /// The value for a key, or nil when unset.
    func value(forKey key: String) -> JSONValue?
    /// Whether an administrator forced the key (a managed preference the user cannot change).
    func isForced(_ key: String) -> Bool
}

/// The real preferences for a domain: managed (MDM) values, then the user's `defaults`.
public struct ManagedPreferences: PreferenceSource {
    public let domain: String

    public init(domain: String = HostConfig.domain) {
        self.domain = domain
        // Pick up profiles installed since the last read.
        CFPreferencesAppSynchronize(domain as CFString)
    }

    public func value(forKey key: String) -> JSONValue? {
        CFPreferencesCopyAppValue(key as CFString, domain as CFString).map { JSONValue(any: $0) }
    }

    public func isForced(_ key: String) -> Bool {
        CFPreferencesAppValueIsForced(key as CFString, domain as CFString)
    }
}

/// Fixed preferences, for tests and for callers that already read them.
public struct StaticPreferences: PreferenceSource {
    public var values: [String: JSONValue]
    public var forced: Set<String>

    public init(_ values: [String: JSONValue] = [:], forced: Set<String> = []) {
        self.values = values
        self.forced = forced
    }

    public func value(forKey key: String) -> JSONValue? { values[key] }
    public func isForced(_ key: String) -> Bool { forced.contains(key) && values[key] != nil }
}
