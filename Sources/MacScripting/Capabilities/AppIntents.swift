import Foundation
import HostKit

/// One App Intents action an app ships (what Shortcuts and Siri can run), read from its compiled
/// `Metadata.appintents/extract.actionsdata`. Reading it runs nothing.
public struct AppIntentAction: Codable, Hashable, Sendable {
    public var identifier: String
    public var title: String
    public var description: String?
    public var parameters: [AppIntentParameter]
    /// The action brings the app to the front when it runs.
    public var opensApp: Bool
    /// Shown in Shortcuts' action list; hidden actions serve widgets, Siri or other actions.
    public var discoverable: Bool
    /// What it returns: `entity:NoteEntity`, `string`, … nil when it returns nothing.
    public var output: String?
    /// `app`, or the extension that provides it.
    public var source: String

    enum CodingKeys: String, CodingKey {
        case identifier, title, description, parameters, discoverable, output, source
        case opensApp = "opens_app"
    }
}

/// One parameter of an App Intents action.
public struct AppIntentParameter: Codable, Hashable, Sendable {
    public var name: String
    public var title: String?
    public var description: String?
    /// `string`, `bool`, `integer`, `double`, `date`, `url`, `file`, `attributed_string`, `entity:NoteEntity`,
    /// `enum:LockOperation`, `[entity:NoteEntity]`, …
    public var type: String
    public var optional: Bool
    /// The cases of an enumeration parameter.
    public var cases: [String]?
}

/// Reads App Intents metadata.
public enum AppIntents {
    /// The actions in one `extract.actionsdata` file, sorted by identifier.
    public static func actions(from data: Data, source: String = "app") throws -> [AppIntentAction] {
        let root: JSONValue
        do { root = try JSONDecoder().decode(JSONValue.self, from: data) } catch {
            throw HostError(.internalError, "The App Intents metadata is not JSON: \(error.localizedDescription)")
        }
        guard let actions = root["actions"]?.objectValue else { return [] }
        var enumCases: [String: [String]] = [:]
        for item in root["enums"]?.arrayValue ?? [] {
            guard let id = item["identifier"]?.stringValue else { continue }
            enumCases[id] = (item["cases"]?.arrayValue ?? []).compactMap { $0["identifier"]?.stringValue }
        }
        return actions.map { key, action in
            AppIntentAction(
                identifier: action["identifier"]?.stringValue ?? key,
                title: text(action["title"]) ?? key,
                description: text(action["descriptionMetadata"]?["descriptionText"]),
                parameters: (action["parameters"]?.arrayValue ?? []).map { parameter($0, enumCases: enumCases) },
                opensApp: action["openAppWhenRun"]?.boolValue ?? false,
                discoverable: action["isDiscoverable"]?.boolValue ?? true,
                output: action["outputType"].flatMap { typeName($0) },
                source: source)
        }.sorted { $0.identifier < $1.identifier }
    }

    /// The actions an app bundle ships: its own, plus those of its App Intents extensions. Widget
    /// configuration intents are left out: Shortcuts does not offer them.
    public static func actions(appURL: URL) -> [AppIntentAction] {
        var found: [AppIntentAction] = []
        if let data = try? Data(contentsOf: metadataURL(appURL)) {
            found += (try? actions(from: data)) ?? []
        }
        for appex in BundleInfo.extensions(appURL) where appex.point == BundleInfo.appIntentsExtensionPoint {
            if let data = try? Data(contentsOf: metadataURL(appex.url)) {
                found += (try? actions(from: data, source: appex.url.deletingPathExtension().lastPathComponent)) ?? []
            }
        }
        return found
    }

    static func metadataURL(_ bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent("Contents/Resources/Metadata.appintents/extract.actionsdata")
    }

    static func parameter(_ json: JSONValue, enumCases: [String: [String]]) -> AppIntentParameter {
        let type = json["valueType"].flatMap { typeName($0) } ?? "unknown"
        let enumID = json["valueType"]?["linkEnumeration"]?["wrapper"]?["identifier"]?.stringValue
        return AppIntentParameter(
            name: json["name"]?.stringValue ?? "",
            title: text(json["title"]),
            description: text(json["parameterDescription"]),
            type: type,
            optional: json["isOptional"]?.boolValue ?? false,
            cases: enumID.flatMap { enumCases[$0] })
    }

    /// A readable name for an App Intents value type.
    static func typeName(_ json: JSONValue) -> String? {
        guard let (kind, body) = json.objectValue?.first else { return nil }
        let wrapper = body["wrapper"] ?? body
        switch kind {
        case "primitive": return primitive(wrapper["typeIdentifier"]?.intValue)
        case "intents": return wrapper["typeIdentifier"]?.intValue == 12 ? "file" : "intents_\(wrapper["typeIdentifier"]?.intValue ?? -1)"
        case "entity": return "entity:" + (wrapper["typeName"]?.stringValue ?? "?")
        case "linkEnumeration": return "enum:" + (wrapper["identifier"]?.stringValue ?? "?")
        case "array": return "[" + (wrapper["memberValueType"].flatMap { typeName($0) } ?? "?") + "]"
        case "measurement": return "measurement"
        case "searchCriteria": return "search_criteria"
        default: return kind
        }
    }

    /// Primitive type identifiers, as observed across the apps on macOS 27 (the format is not documented).
    static func primitive(_ id: Int?) -> String {
        switch id {
        case 0: return "string"
        case 1: return "bool"
        case 2: return "integer"
        case 7: return "double"
        case 8: return "date"
        case 11: return "url"
        case 12: return "attributed_string"
        default: return "primitive_\(id ?? -1)"
        }
    }

    /// A localizable string's development-language text.
    static func text(_ json: JSONValue?) -> String? {
        guard let key = json?["key"]?.stringValue ?? json?.stringValue, !key.isEmpty else { return nil }
        return key
    }
}
