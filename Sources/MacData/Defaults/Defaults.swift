import CoreFoundation
import Foundation
import HostKit

/// What a defaults write changed.
public struct DefaultsChange: Codable, Hashable, Sendable {
    public var domain: String
    public var key: String
    /// The value before, losslessly tagged (see `PlistJSON`); nil when the key did not exist.
    public var oldValue: JSONValue?
    public var newValue: JSONValue?
    /// False when the key already held the value, so nothing was written or recorded.
    public var changed: Bool

    enum CodingKeys: String, CodingKey {
        case domain, key, changed
        case oldValue = "old_value", newValue = "new_value"
    }
}

/// Any app's preferences (or the global domain), read and written through CFPreferences for the current user
/// and any host, as `defaults` does. Running apps may cache values until they relaunch.
public struct Defaults: Sendable {
    public init() {}

    /// One value, or nil when the key is not set.
    public func read(domain: String, key: String) throws -> JSONValue? {
        let domain = try Self.domain(domain)
        try Self.validate(key: key)
        return CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            .map { PlistJSON.json(from: $0) }
    }

    /// Every key the domain sets for the current user.
    public func read(domain: String) throws -> [String: JSONValue] {
        let domain = try Self.domain(domain)
        guard let keys = CFPreferencesCopyKeyList(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String],
              let values = CFPreferencesCopyMultiple(keys as CFArray, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                as? [String: Any] else { return [:] }
        return values.mapValues { PlistJSON.json(from: $0) }
    }

    /// Sets a key (nil removes it), checks it took, and records `.defaultsWritten` with a `.restoreDefault`
    /// undo holding the old value. Keys an administrator manages are `policy_denied`.
    @discardableResult
    public func write(domain: String, key: String, value: JSONValue?, ledger: LedgerRecorder? = nil) throws -> DefaultsChange {
        let cfDomain = try Self.domain(domain)
        try Self.validate(key: key)
        guard !CFPreferencesAppValueIsForced(key as CFString, cfDomain) else {
            throw HostError(.policyDenied, "\(domain) \(key) is managed by an administrator")
        }
        let newPlist = try value.map(PlistJSON.plist(from:))
        let old = CFPreferencesCopyValue(key as CFString, cfDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let oldJSON = old.map { PlistJSON.json(from: $0, preservingRealType: true) }
        if Self.same(old, newPlist) {
            return DefaultsChange(domain: domain, key: key, oldValue: oldJSON, newValue: value, changed: false)
        }
        try Self.set(newPlist, key: key, domain: cfDomain, label: domain)
        ledger?.record(LedgerEntry(
            kind: .defaultsWritten, subject: ["domain": .string(domain), "key": .string(key)],
            undo: .restoreDefault(domain: domain, key: key, oldValue: oldJSON), cleanupByDefault: false
        ))
        return DefaultsChange(domain: domain, key: key, oldValue: oldJSON, newValue: value, changed: true)
    }

    /// Removes a key; the same as writing nil.
    @discardableResult
    public func delete(domain: String, key: String, ledger: LedgerRecorder? = nil) throws -> DefaultsChange {
        try write(domain: domain, key: key, value: nil, ledger: ledger)
    }

    /// Puts back a value from a `.restoreDefault` undo, recording nothing.
    public func restore(domain: String, key: String, oldValue: JSONValue?) throws {
        let cfDomain = try Self.domain(domain)
        try Self.set(try oldValue.map(PlistJSON.plist(from:)), key: key, domain: cfDomain, label: domain)
    }

    private static func set(_ value: Any?, key: String, domain: CFString, label: String) throws {
        CFPreferencesSetValue(key as CFString, value.map { $0 as AnyObject }, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw HostError(.commandFailed, "Could not save \(label) preferences")
        }
        let stored = CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard same(stored, value) else { throw HostError(.commandFailed, "\(label) \(key) did not keep the new value") }
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return CFEqual(a as CFTypeRef, b as CFTypeRef)
        default: return false
        }
    }

    /// The CFPreferences domain for a name. `NSGlobalDomain` and `-g` mean the global domain. Paths are refused,
    /// because CFPreferences would write any plist file they named.
    static func domain(_ name: String) throws -> CFString {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if ["NSGlobalDomain", "-g", "-globalDomain", "Apple Global Domain"].contains(trimmed) { return kCFPreferencesAnyApplication }
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.hasPrefix("~"), !trimmed.hasPrefix("."), !trimmed.contains("\0") else {
            throw HostError.invalidArguments("Invalid defaults domain \(name); use a bundle id such as com.apple.dock")
        }
        return trimmed as CFString
    }

    static func validate(key: String) throws {
        guard !key.isEmpty, !key.contains("\0") else { throw HostError.invalidArguments("defaults key must not be empty") }
    }
}
