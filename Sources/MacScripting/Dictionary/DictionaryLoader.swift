import Carbon
import Foundation
import HostKit

/// Loads apps' scripting dictionaries from their bundles, without launching them, and caches them by
/// bundle path and modification date.
public enum DictionaryLoader {
    private static let cache = DictionaryCache()

    /// The app's dictionary. Tries the OSA framework first (it also translates older .scriptSuite and
    /// .scriptTerminology dictionaries, as TextEdit still ships), then the sdef the Info.plist names,
    /// then any sdef in Contents/Resources, then /usr/bin/sdef.
    public static func load(appURL: URL, parser: SdefParser = SdefParser()) throws -> ScriptingDictionary {
        let stamp = (try? FileManager.default.attributesOfItem(atPath: appURL.path)[.modificationDate] as? Date) ?? .distantPast
        if let cached = cache.get(appURL.path, stamp) { return cached }
        guard let data = sdefData(appURL) else {
            throw HostError(.notFound, "\(appURL.lastPathComponent) has no scripting dictionary", details: ["path": .string(appURL.path)])
        }
        let dictionary = try parser.parse(data)
        cache.set(appURL.path, stamp, dictionary)
        return dictionary
    }

    /// The raw sdef XML for an app, or nil when it is not scriptable.
    public static func sdefData(_ appURL: URL) -> Data? {
        var copied: Unmanaged<CFData>?
        if OSACopyScriptingDefinitionFromURL(appURL as CFURL, 0, &copied) == noErr, let data = copied?.takeRetainedValue() as Data?, !data.isEmpty {
            return data
        }
        let resources = appURL.appendingPathComponent("Contents/Resources")
        if let name = Bundle(url: appURL)?.object(forInfoDictionaryKey: "OSAScriptingDefinition") as? String,
           let data = try? Data(contentsOf: resources.appendingPathComponent(name)) {
            return data
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)) ?? []
        if let sdef = files.filter({ $0.pathExtension == "sdef" }).sorted(by: { $0.path < $1.path }).first, let data = try? Data(contentsOf: sdef) {
            return data
        }
        return sdefTool(appURL)
    }

    /// /usr/bin/sdef, bounded to a few seconds since it can load the app's frameworks.
    static func sdefTool(_ appURL: URL) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sdef")
        process.arguments = [appURL.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let done = DispatchSemaphore(value: 0)
        let collected = DataBox()
        DispatchQueue.global().async {
            collected.data = output.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        guard done.wait(timeout: .now() + 5) == .success else {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0, !collected.data.isEmpty else { return nil }
        return collected.data
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}

private final class DictionaryCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (Date, ScriptingDictionary)] = [:]

    func get(_ path: String, _ stamp: Date) -> ScriptingDictionary? {
        lock.withLock { entries[path].flatMap { $0.0 == stamp ? $0.1 : nil } }
    }

    func set(_ path: String, _ stamp: Date, _ dictionary: ScriptingDictionary) {
        lock.withLock { entries[path] = (stamp, dictionary) }
    }
}
