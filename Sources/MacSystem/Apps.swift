import AppKit
import Foundation
import HostKit

/// Running apps, through NSWorkspace. NSWorkspace state is updated on the main run loop; a host that
/// never runs one sees a stale list, so the host's process keeps a main run loop going.
public enum RunningApps {
    /// Apps with a user interface (regular and accessory), the front one marked.
    public static func list(includeAccessory: Bool = false) -> [AppInfo] {
        NSWorkspace.shared.runningApplications
            .filter { includeAccessory ? $0.activationPolicy != .prohibited : $0.activationPolicy == .regular }
            .compactMap(info)
    }

    public static func app(_ pid: pid_t) -> NSRunningApplication? {
        NSRunningApplication(processIdentifier: pid)
    }

    public static func info(_ pid: pid_t) -> AppInfo? {
        app(pid).flatMap(info)
    }

    public static func info(_ app: NSRunningApplication) -> AppInfo? {
        guard !app.isTerminated else { return nil }
        let policy: String
        switch app.activationPolicy {
        case .regular: policy = "regular"
        case .accessory: policy = "accessory"
        default: policy = "prohibited"
        }
        return AppInfo(
            pid: app.processIdentifier,
            name: app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "pid \(app.processIdentifier)",
            bundleID: app.bundleIdentifier,
            bundlePath: app.bundleURL?.path,
            frontmost: app.isActive,
            hidden: app.isHidden,
            activationPolicy: policy
        )
    }

    /// Running instances of a bundle id.
    public static func running(bundleID: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    }

    /// Find a running app by pid, bundle id or name (case-insensitive), front app first.
    public static func find(_ query: String) -> AppInfo? {
        if let pid = Int32(query), let found = info(pid) { return found }
        let apps = list(includeAccessory: true).sorted { $0.frontmost && !$1.frontmost }
        return apps.first { $0.bundleID?.caseInsensitiveCompare(query) == .orderedSame }
            ?? apps.first { $0.name.caseInsensitiveCompare(query) == .orderedSame }
    }

    public static var frontmost: AppInfo? {
        NSWorkspace.shared.frontmostApplication.flatMap(info)
    }

    /// The installed app for a bundle id or name, without launching it.
    public static func installedURL(_ query: String) -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: query) { return url }
        let name = query.hasSuffix(".app") ? query : query + ".app"
        for directory in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                          NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// Whether the app embeds Chromium (Chrome, Edge, Electron apps…): those filter synthetic events and
    /// need accessibility switched on explicitly.
    public static func isChromium(_ pid: pid_t) -> Bool {
        guard let bundle = app(pid)?.bundleURL else { return false }
        let frameworks = bundle.appendingPathComponent("Contents/Frameworks")
        let markers = ["Electron Framework.framework", "Chromium Embedded Framework.framework"]
        if markers.contains(where: { FileManager.default.fileExists(atPath: frameworks.appendingPathComponent($0).path) }) { return true }
        let id = app(pid)?.bundleIdentifier ?? ""
        return ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
                "org.chromium.Chromium", "com.operasoftware.Opera"].contains { id.hasPrefix($0) }
    }
}
