import Foundation
import HostKit

/// The settings keys, as administrators write them in a configuration profile or `defaults`.
public enum ConfigKey: String, CaseIterable, Codable, Sendable {
    case allowedApps = "AllowedApps"
    case deniedApps = "DeniedApps"
    case privateAPIsEnabled = "PrivateAPIsEnabled"
    case rawInputToolsEnabled = "RawInputToolsEnabled"
    case shellEnabled = "ShellEnabled"
    case scriptingEnabled = "ScriptingEnabled"
    case fileWriteRoots = "FileWriteRoots"
    case approvalRequiredRisks = "ApprovalRequiredRisks"
    case auditLogDirectory = "AuditLogDirectory"
    case auditExportCommand = "AuditExportCommand"
    case tracesEnabled = "TracesEnabled"
    case telemetryEnabled = "TelemetryEnabled"
    case killSwitchOnUserInput = "KillSwitchOnUserInput"
    case killSwitchHotkey = "KillSwitchHotkey"
    case maxConcurrentTasks = "MaxConcurrentTasks"

    /// Set this key on `config` from a JSON or property-list value; throws `invalid_arguments` on a bad value.
    public func apply(_ value: JSONValue, to config: inout HostConfig) throws {
        switch self {
        case .allowedApps: config.allowedApps = try strings(value)
        case .deniedApps: config.deniedApps = try strings(value)
        case .privateAPIsEnabled: config.privateAPIsEnabled = try bool(value)
        case .rawInputToolsEnabled: config.rawInputToolsEnabled = try callerSwitch(value, current: config.rawInputToolsEnabled)
        case .shellEnabled: config.shellEnabled = try bool(value)
        case .scriptingEnabled: config.scriptingEnabled = try bool(value)
        case .fileWriteRoots: config.fileWriteRoots = try strings(value).map(HostPaths.expand)
        case .approvalRequiredRisks:
            config.approvalRequiredRisks = Set(try strings(value).map { name in
                guard let risk = RiskCategory(rawValue: name.lowercased()) else {
                    throw HostError.invalidArguments("\(rawValue): unknown risk \(name); use delete, send, purchase or close")
                }
                return risk
            })
        case .auditLogDirectory:
            let path = try string(value)
            guard !path.isEmpty else { throw HostError.invalidArguments("\(rawValue) must not be empty") }
            config.auditLogDirectory = HostPaths.expand(path)
        case .auditExportCommand: config.auditExportCommand = try command(value)
        case .tracesEnabled: config.tracesEnabled = try bool(value)
        case .telemetryEnabled: config.telemetryEnabled = try bool(value)
        case .killSwitchOnUserInput: config.killSwitchOnUserInput = try bool(value)
        case .killSwitchHotkey:
            let chord = try KeyChord(parsing: try string(value))
            // A bare key would trip on ordinary typing.
            guard !chord.modifiers.isEmpty else { throw HostError.invalidArguments("\(rawValue) needs at least one modifier") }
            config.killSwitchHotkey = chord
        case .maxConcurrentTasks:
            guard let count = value.intValue, (1...16).contains(count) else {
                throw HostError.invalidArguments("\(rawValue) must be a whole number from 1 to 16")
            }
            config.maxConcurrentTasks = count
        }
    }

    /// This key's value in `config`, as it would be written.
    public func value(in config: HostConfig) -> JSONValue {
        switch self {
        case .allowedApps: return .array(config.allowedApps.map(JSONValue.string))
        case .deniedApps: return .array(config.deniedApps.map(JSONValue.string))
        case .privateAPIsEnabled: return .bool(config.privateAPIsEnabled)
        case .rawInputToolsEnabled:
            return ["local": .bool(config.rawInputToolsEnabled.local), "remote": .bool(config.rawInputToolsEnabled.remote)]
        case .shellEnabled: return .bool(config.shellEnabled)
        case .scriptingEnabled: return .bool(config.scriptingEnabled)
        case .fileWriteRoots: return .array(config.fileWriteRoots.map(JSONValue.string))
        case .approvalRequiredRisks: return .array(config.approvalRequiredRisks.map(\.rawValue).sorted().map(JSONValue.string))
        case .auditLogDirectory: return .string(config.auditLogDirectory)
        case .auditExportCommand: return config.auditExportCommand.map { .array($0.map(JSONValue.string)) } ?? .null
        case .tracesEnabled: return .bool(config.tracesEnabled)
        case .telemetryEnabled: return .bool(config.telemetryEnabled)
        case .killSwitchOnUserInput: return .bool(config.killSwitchOnUserInput)
        case .killSwitchHotkey: return .string(config.killSwitchHotkey.description)
        case .maxConcurrentTasks: return .number(Double(config.maxConcurrentTasks))
        }
    }

    // MARK: Value parsing

    private func bool(_ value: JSONValue) throws -> Bool {
        if let bool = value.boolValue { return bool }
        // `defaults write -int 1` and some MDM consoles store switches as integers.
        if let int = value.intValue, int == 0 || int == 1 { return int == 1 }
        throw HostError.invalidArguments("\(rawValue) must be true or false")
    }

    private func string(_ value: JSONValue) throws -> String {
        guard let string = value.stringValue else { throw HostError.invalidArguments("\(rawValue) must be a string") }
        return string
    }

    private func strings(_ value: JSONValue) throws -> [String] {
        if let single = value.stringValue { return [single] }
        guard let array = value.arrayValue else { throw HostError.invalidArguments("\(rawValue) must be an array of strings") }
        return try array.map { item in
            guard let string = item.stringValue else { throw HostError.invalidArguments("\(rawValue) must be an array of strings") }
            return string
        }
    }

    private func callerSwitch(_ value: JSONValue, current: CallerSwitch) throws -> CallerSwitch {
        if value.objectValue == nil { return CallerSwitch(try bool(value)) }
        var result = current
        if let local = value["local"] { result.local = try bool(local) }
        if let remote = value["remote"] { result.remote = try bool(remote) }
        return result
    }

    private func command(_ value: JSONValue) throws -> [String]? {
        if value.isNull { return nil }
        // A single string is a shell command line, as admins usually write it.
        if let line = value.stringValue { return line.isEmpty ? nil : ["/bin/sh", "-c", line] }
        let parts = try strings(value)
        return parts.isEmpty ? nil : parts
    }
}
