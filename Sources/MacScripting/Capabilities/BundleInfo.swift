import Foundation

/// An app bundle's Info.plist, read from disk. `Bundle(url:)` is not used: it caches per process and
/// would keep showing an app's old Info.plist after the app updates.
struct BundleInfo {
    static let appIntentsExtensionPoint = "com.apple.appintents-extension"
    static let intentsExtensionPoint = "com.apple.intents-service"

    let url: URL
    let plist: [String: Any]

    init(_ bundleURL: URL) {
        url = bundleURL
        let path = bundleURL.appendingPathComponent("Contents/Info.plist")
        let data = (try? Data(contentsOf: path)) ?? Data()
        plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
    }

    var bundleID: String? { plist["CFBundleIdentifier"] as? String }
    var name: String {
        plist["CFBundleDisplayName"] as? String ?? plist["CFBundleName"] as? String ?? url.deletingPathExtension().lastPathComponent
    }
    var version: String? { plist["CFBundleShortVersionString"] as? String ?? plist["CFBundleVersion"] as? String }
    var appleScriptEnabled: Bool { (plist["NSAppleScriptEnabled"] as? Bool) ?? ((plist["NSAppleScriptEnabled"] as? String) == "YES") }
    var scriptingDefinition: String? { plist["OSAScriptingDefinition"] as? String }
    var extensionPoint: String? {
        (plist["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String
            ?? (plist["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String
    }

    var urlSchemes: [URLScheme] {
        (plist["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { type in
            (type["CFBundleURLSchemes"] as? [String] ?? []).map { URLScheme(scheme: $0.lowercased(), name: type["CFBundleURLName"] as? String) }
        }
    }

    var documentTypes: [DocumentType] {
        (plist["CFBundleDocumentTypes"] as? [[String: Any]] ?? []).map { type in
            DocumentType(name: type["CFBundleTypeName"] as? String, role: type["CFBundleTypeRole"] as? String,
                         contentTypes: type["LSItemContentTypes"] as? [String] ?? [],
                         extensions: (type["CFBundleTypeExtensions"] as? [String] ?? []).filter { $0 != "*" },
                         rank: type["LSHandlerRank"] as? String)
        }
    }

    /// SiriKit intents the app handles itself (the older mechanism, before App Intents).
    var intentsSupported: [String] {
        let own = plist["INIntentsSupported"] as? [String] ?? []
        let attributes = (plist["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
        return own + (attributes?["IntentsSupported"] as? [String] ?? [])
    }

    struct Extension {
        let url: URL
        let point: String?
        let info: BundleInfo
    }

    /// The app's extensions in Contents/PlugIns and Contents/Extensions.
    static func extensions(_ appURL: URL) -> [Extension] {
        ["Contents/PlugIns", "Contents/Extensions"].flatMap { folder -> [Extension] in
            let directory = appURL.appendingPathComponent(folder)
            let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            return items.filter { $0.pathExtension == "appex" }.sorted { $0.path < $1.path }.map { url in
                let info = BundleInfo(url)
                return Extension(url: url, point: info.extensionPoint, info: info)
            }
        }
    }
}

/// A URL scheme the app opens (`CFBundleURLTypes`).
public struct URLScheme: Codable, Hashable, Sendable {
    public var scheme: String
    public var name: String?
}

/// A document type the app declares (`CFBundleDocumentTypes`).
public struct DocumentType: Codable, Hashable, Sendable {
    public var name: String?
    /// Editor, Viewer, Shell or None.
    public var role: String?
    public var contentTypes: [String]
    public var extensions: [String]
    /// Owner, Default, Alternate or None.
    public var rank: String?

    enum CodingKeys: String, CodingKey {
        case name, role, extensions, rank
        case contentTypes = "content_types"
    }
}
