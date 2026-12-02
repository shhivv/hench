import Foundation
import HostKit

/// Which layer a setting's effective value came from.
public enum ConfigSource: String, Codable, Sendable {
    /// Compiled into the host.
    case defaults
    /// Unforced preferences in the domain: `defaults write`, or an MDM "set once" value.
    case preferences
    /// The user's settings file.
    case user
    /// A forced managed preference: locked, nobody below can override it.
    case managed
}

/// Settings as loaded, with where each came from and anything that could not be used.
public struct LoadedHostConfig: Sendable {
    public var config: HostConfig
    public var sources: [ConfigKey: ConfigSource]
    /// Values that were ignored, with why (wrong type, unknown key).
    public var problems: [String]

    /// Whether an administrator forced the key.
    public func isLocked(_ key: ConfigKey) -> Bool { sources[key] == .managed }

    /// Every key with its value, source and lock, for `status`.
    public var json: JSONValue {
        .object(Dictionary(uniqueKeysWithValues: ConfigKey.allCases.map { key in
            (key.rawValue, ["value": key.value(in: config), "source": .string((sources[key] ?? .defaults).rawValue),
                            "locked": .bool(isLocked(key))])
        }))
    }
}

/// Loads the layered settings: compiled defaults, then unforced preferences, then the user's settings file,
/// then forced managed preferences, which nothing can override.
public struct HostConfigStore: Sendable {
    public let userSettingsURL: URL?
    public let preferences: PreferenceSource

    /// Tests pass a temporary settings file and `StaticPreferences`; the app uses the defaults.
    public init(userSettingsURL: URL? = HostPaths.userSettings, preferences: PreferenceSource = ManagedPreferences()) {
        self.userSettingsURL = userSettingsURL
        self.preferences = preferences
    }

    /// The effective settings now. Bad values are skipped (and listed in `problems`), never fatal.
    public func load() -> LoadedHostConfig {
        var loaded = LoadedHostConfig(config: HostConfig(), sources: [:], problems: [])
        for key in ConfigKey.allCases {
            guard let value = preferences.value(forKey: key.rawValue), !preferences.isForced(key.rawValue) else { continue }
            apply(key, value, .preferences, to: &loaded)
        }
        for (name, value) in readUserFile(problems: &loaded.problems).sorted(by: { $0.key < $1.key }) {
            guard let key = ConfigKey(rawValue: name) else {
                loaded.problems.append("\(name) in the settings file is not a setting")
                continue
            }
            apply(key, value, .user, to: &loaded)
        }
        for key in ConfigKey.allCases where preferences.isForced(key.rawValue) {
            guard let value = preferences.value(forKey: key.rawValue) else { continue }
            apply(key, value, .managed, to: &loaded)
        }
        for problem in loaded.problems { HostLog.logger("engine").warning("Settings: \(problem, privacy: .public)") }
        return loaded
    }

    /// Change one setting in the user's file (nil removes it). Refuses keys an administrator forced.
    @discardableResult
    public func setUserValue(_ value: JSONValue?, for key: ConfigKey) throws -> LoadedHostConfig {
        if preferences.isForced(key.rawValue) {
            throw HostError(.configLocked, "\(key.rawValue) is set by your administrator")
        }
        guard let url = userSettingsURL else { throw HostError.unsupported("No settings file is configured") }
        if let value {
            var scratch = HostConfig()
            try key.apply(value, to: &scratch)
        }
        var ignored: [String] = []
        var settings = readUserFile(problems: &ignored)
        settings[key.rawValue] = value
        try HostPaths.ensureDirectory(url.deletingLastPathComponent())
        let data = Data(JSONValue.object(settings).jsonString(pretty: true).utf8)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return load()
    }

    private func apply(_ key: ConfigKey, _ value: JSONValue, _ source: ConfigSource, to loaded: inout LoadedHostConfig) {
        do {
            try key.apply(value, to: &loaded.config)
            loaded.sources[key] = source
        } catch {
            loaded.problems.append("\(source.rawValue) \(HostError.from(error).message)")
        }
    }

    private func readUserFile(problems: inout [String]) -> [String: JSONValue] {
        guard let url = userSettingsURL, FileManager.default.fileExists(atPath: url.path) else { return [:] }
        do {
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url))
            guard let object = value.objectValue else {
                problems.append("The settings file is not a JSON object")
                return [:]
            }
            return object
        } catch {
            problems.append("The settings file is not valid JSON")
            return [:]
        }
    }
}
