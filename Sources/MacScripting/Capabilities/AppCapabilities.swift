import AppKit
import Foundation
import HostKit

/// What an app offers each semantic channel, read from its bundle without launching or scripting it.
/// The router reads this to choose a channel for a step: scripting, Shortcuts / App Intents, a URL scheme,
/// opening a document, and only then the GUI.
public struct AppProfile: Codable, Hashable, Sendable {
    public var name: String
    public var bundleID: String?
    public var version: String?
    public var path: String
    /// Has a scripting dictionary that loads.
    public var scriptable: Bool
    public var scripting: ScriptingSummary?
    /// Why a dictionary the app declares did not load.
    public var scriptingError: String?
    public var appIntents: [AppIntentAction]
    /// App Intents extensions whose actions are not readable from metadata files (Safari's).
    public var appIntentsExtensions: [String]
    /// SiriKit intents the app or its Intents extension handles.
    public var siriIntents: [String]
    public var urlSchemes: [URLScheme]
    public var documentTypes: [DocumentType]
    /// Shortcuts lists actions for this app (discoverable App Intents, an App Intents extension or SiriKit intents).
    public var hasShortcutsActions: Bool

    enum CodingKeys: String, CodingKey {
        case name, version, path, scriptable, scripting
        case bundleID = "bundle_id", scriptingError = "scripting_error", appIntents = "app_intents"
        case appIntentsExtensions = "app_intents_extensions", siriIntents = "siri_intents", urlSchemes = "url_schemes"
        case documentTypes = "document_types", hasShortcutsActions = "has_shortcuts_actions"
    }

    /// Semantic channels available, most semantic first: `scripting`, `shortcuts`, `url_scheme`, `open_document`.
    public var channels: [String] {
        var channels: [String] = []
        if scriptable { channels.append("scripting") }
        if hasShortcutsActions { channels.append("shortcuts") }
        if !urlSchemes.isEmpty { channels.append("url_scheme") }
        if documentTypes.contains(where: { $0.role == "Editor" || $0.role == "Viewer" }) { channels.append("open_document") }
        return channels
    }

    /// Counts per channel, for a compact listing.
    public var counts: JSONValue {
        [
            "commands": .number(Double(scripting?.commandCount ?? 0)), "classes": .number(Double(scripting?.classCount ?? 0)),
            "app_intents": .number(Double(appIntents.count)), "discoverable_app_intents": .number(Double(appIntents.filter(\.discoverable).count)),
            "siri_intents": .number(Double(siriIntents.count)), "url_schemes": .number(Double(urlSchemes.count)),
            "document_types": .number(Double(documentTypes.count)),
        ]
    }

    /// The profile as JSON, with `channels` and `counts` added.
    public var json: JSONValue {
        var object = (try? JSONValue.encode(self))?.objectValue ?? [:]
        object["channels"] = .array(channels.map(JSONValue.string))
        object["counts"] = counts
        return .object(object)
    }
}

/// A scripting dictionary in brief.
public struct ScriptingSummary: Codable, Hashable, Sendable {
    /// A visible suite and how much it holds.
    public struct Suite: Codable, Hashable, Sendable {
        public var name: String
        public var code: String?
        public var commands: Int
        public var classes: Int
    }

    /// Visible suites.
    public var suites: [Suite]
    /// Visible commands, get and set included (every object model answers them).
    public var commandCount: Int
    public var classCount: Int
    public var commands: [String]
    /// What the application object contains directly (`document`, `window`, `tab`…): where specifiers start.
    public var keyClasses: [String]

    enum CodingKeys: String, CodingKey {
        case suites, commands
        case commandCount = "command_count", classCount = "class_count", keyClasses = "key_classes"
    }

    init(_ dictionary: ScriptingDictionary) {
        suites = dictionary.suites.filter { !$0.hidden }.map {
            Suite(name: $0.name, code: $0.code, commands: $0.commands.filter { !$0.hidden }.count, classes: $0.classes.filter { !$0.hidden }.count)
        }
        let visible = dictionary.commands.filter { !$0.hidden }
        commandCount = visible.count
        commands = visible.map(\.name)
        classCount = dictionary.classes.filter { !$0.hidden }.count
        keyClasses = dictionary.topLevelClasses
    }
}

/// Builds `AppProfile`s, cached per app until its Info.plist changes.
public enum AppCapabilities {
    private static let cache = ProfileCache()

    /// The app's profile. Reads files only; nothing is launched or sent. The first call for an app can take
    /// a few seconds (some dictionaries come from running `sdef`), so call it off the main thread.
    public static func profile(appURL: URL) throws -> AppProfile {
        let appURL = appURL.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: appURL.appendingPathComponent("Contents").path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw HostError(.notFound, "\(appURL.path) is not an app bundle")
        }
        let info = BundleInfo(appURL)
        let stamp = (try? FileManager.default.attributesOfItem(atPath: appURL.appendingPathComponent("Contents/Info.plist").path)[.modificationDate] as? Date) ?? .distantPast
        if let cached = cache.get(appURL.path, stamp) { return cached }

        var scripting: ScriptingSummary?
        var scriptingError: String?
        do {
            scripting = ScriptingSummary(try DictionaryLoader.load(appURL: appURL))
        } catch let error as HostError where error.code == .notFound {
            if info.appleScriptEnabled || info.scriptingDefinition != nil { scriptingError = error.message }
        } catch {
            scriptingError = HostError.from(error).message
        }

        let extensions = BundleInfo.extensions(appURL)
        let intents = AppIntents.actions(appURL: appURL)
        let intentSources = Set(intents.map(\.source))
        let opaqueExtensions = extensions.filter { $0.point == BundleInfo.appIntentsExtensionPoint }
            .map { $0.url.deletingPathExtension().lastPathComponent }.filter { !intentSources.contains($0) }
        let siri = (info.intentsSupported + extensions.filter { $0.point == BundleInfo.intentsExtensionPoint }.flatMap(\.info.intentsSupported))
        let siriIntents = Array(Set(siri)).sorted()

        let profile = AppProfile(
            name: info.name, bundleID: info.bundleID, version: info.version, path: appURL.path,
            scriptable: scripting != nil, scripting: scripting, scriptingError: scriptingError,
            appIntents: intents, appIntentsExtensions: opaqueExtensions, siriIntents: siriIntents,
            urlSchemes: info.urlSchemes, documentTypes: info.documentTypes,
            hasShortcutsActions: intents.contains(where: \.discoverable) || !opaqueExtensions.isEmpty || !siriIntents.isEmpty)
        cache.put(appURL.path, stamp, profile)
        return profile
    }

    /// The profile of the installed app with this bundle id.
    public static func profile(bundleID: String) throws -> AppProfile {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw HostError(.notFound, "No app with bundle id \(bundleID) is installed")
        }
        return try profile(appURL: url)
    }
}

final class ProfileCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (Date, AppProfile)] = [:]

    func get(_ path: String, _ stamp: Date) -> AppProfile? {
        lock.withLock { entries[path].flatMap { $0.0 == stamp ? $0.1 : nil } }
    }

    func put(_ path: String, _ stamp: Date, _ profile: AppProfile) {
        lock.withLock { entries[path] = (stamp, profile) }
    }
}
