import Darwin
import Foundation
import HostKit

/// Private symbols the host uses (SkyLight events, AX hierarchy reads, window ids). Each is resolved once.
/// A feature that needs one calls `require`, which throws `private_api_unavailable` rather than falling back
/// silently, so status reports and callers can see exactly what is missing. An administrator can turn all
/// private APIs off (`enabled = false`, from managed preferences); the host then uses public channels only.
public enum PrivateAPI {
    public static let skyLight = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    public static let applicationServices = "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices"
    public static let hiServices = "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/HIServices"
    public static let coreGraphics = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handles: [String: UnsafeMutableRawPointer] = [:]
    nonisolated(unsafe) private static var symbols: [String: UnsafeMutableRawPointer?] = [:]
    nonisolated(unsafe) private static var _enabled = true

    /// Whether private APIs may be used at all. Turned off by managed preferences or for testing public paths.
    public static var enabled: Bool {
        get { lock.withLock { _enabled } }
        set { lock.withLock { _enabled = newValue } }
    }

    /// The symbol's address, or nil when the framework or symbol is missing (or private APIs are off).
    /// Frameworks are searched in order, then every loaded image.
    public static func address(_ name: String, in frameworks: [String] = [skyLight, hiServices, applicationServices, coreGraphics]) -> UnsafeMutableRawPointer? {
        lock.lock()
        defer { lock.unlock() }
        guard _enabled else { return nil }
        if let cached = symbols[name] { return cached }
        var found: UnsafeMutableRawPointer?
        for path in frameworks {
            let handle: UnsafeMutableRawPointer?
            if let open = handles[path] { handle = open }
            else if let open = dlopen(path, RTLD_LAZY | RTLD_GLOBAL) { handles[path] = open; handle = open }
            else { handle = nil }
            if let handle, let pointer = dlsym(handle, name) { found = pointer; break }
        }
        if found == nil { found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) }  // RTLD_DEFAULT
        symbols[name] = found
        return found
    }

    /// The symbol as a C function type, or nil.
    public static func symbol<T>(_ name: String, as type: T.Type, in frameworks: [String]? = nil) -> T? {
        let pointer = frameworks.map { address(name, in: $0) } ?? address(name)
        guard let pointer else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    /// The symbol, or `private_api_unavailable` naming it and the feature that needed it.
    public static func require<T>(_ name: String, as type: T.Type, for feature: String) throws -> T {
        guard enabled else {
            throw HostError(.privateAPIUnavailable, "\(feature) needs a private macOS API, and private APIs are turned off",
                            details: ["symbol": .string(name)])
        }
        guard let resolved = symbol(name, as: type) else {
            throw HostError(.privateAPIUnavailable, "\(feature) needs \(name), which this macOS (\(MacOS.versionString)) does not export",
                            details: ["symbol": .string(name)])
        }
        return resolved
    }

    public static func isAvailable(_ name: String) -> Bool { address(name) != nil }

    /// Every symbol looked up so far, with whether it resolved: for `status`.
    public static func report() -> [String: Bool] {
        lock.withLock { symbols.mapValues { $0 != nil } }
    }
}

public enum MacOS {
    public static var version: OperatingSystemVersion { ProcessInfo.processInfo.operatingSystemVersion }
    public static var versionString: String {
        let v = version
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
    public static func atLeast(_ major: Int, _ minor: Int = 0) -> Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0))
    }
}
