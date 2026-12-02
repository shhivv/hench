import Contacts
import EventKit
import Foundation
import HostKit

/// Access to calendars, reminders or contacts, as the system reports it. Reading it never prompts.
public enum PIMAuthorization: String, Codable, Sendable {
    case notDetermined = "not_determined"
    case restricted
    case denied
    case fullAccess = "full_access"
    /// Calendars only: new items can be saved, nothing can be read.
    case writeOnly = "write_only"

    init(_ status: EKAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied: self = .denied
        case .writeOnly: self = .writeOnly
        case .fullAccess: self = .fullAccess
        @unknown default: self = .denied
        }
    }

    init(_ status: CNAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied: self = .denied
        case .authorized: self = .fullAccess
        @unknown default: self = .denied
        }
    }

    public var canRead: Bool { self == .fullAccess }
    public var canWrite: Bool { self == .fullAccess || self == .writeOnly }

    func requireRead(_ what: String) throws { try require(canRead, what) }
    func requireWrite(_ what: String) throws { try require(canWrite, what) }

    /// `consent_required` before the user has been asked, `permission_denied` after a refusal.
    private func require(_ allowed: Bool, _ what: String) throws {
        guard !allowed else { return }
        if self == .notDetermined {
            throw HostError(.consentRequired, "The host has not been given access to \(what); request access first (macOS asks the user)")
        }
        throw HostError(.permissionDenied, "The host may not use \(what) (\(rawValue)); the user can allow it in System Settings > Privacy & Security")
    }

    /// Requesting access without a usage description in the host's Info.plist fails (or crashes), so refuse first.
    static func requireUsageDescription(_ key: String) throws {
        guard Bundle.main.object(forInfoDictionaryKey: key) != nil else {
            throw HostError(.permissionDenied, "The host's Info.plist has no \(key), so macOS cannot ask the user", details: ["key": .string(key)])
        }
    }
}
