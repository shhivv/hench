import AppKit
import Foundation
import HostKit
import MacSystem

/// Launching, quitting, hiding and showing apps without taking the user's focus. Apps the run launched are
/// recorded with a `.quitApp` undo and cleaned up by default.
public struct AppLifecycle: Sendable {
    public let protectedPaths: ProtectedPaths

    public init(protectedPaths: ProtectedPaths = .standard) { self.protectedPaths = protectedPaths }

    /// The installed app for a name ("Calculator"), bundle id ("com.apple.calculator") or path.
    public static func installedApp(_ app: String) throws -> URL {
        let query = app.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { throw HostError.invalidArguments("app must not be empty") }
        if query.hasPrefix("/") || query.hasPrefix("~") {
            let path = try PathResolver.absolute(query)
            guard path.hasSuffix(".app"), FileOps.isDirectory(path) else { throw HostError.notFound("No app at \(app)") }
            return URL(fileURLWithPath: path)
        }
        guard let url = RunningApps.installedURL(query) else { throw HostError.notFound("No installed app named \(app)") }
        return url
    }

    /// Opens an app (and documents) without activating it. `hidden` applies only when this call starts the app,
    /// so the user's own windows are never hidden; `freshState` keeps their saved windows from reopening; a
    /// `waitForWindow` deadline returns once the app has a window. Records `.appLaunched` only when it started
    /// the app, and `.documentOpened` (closing the new window) when an already running app opened documents.
    public func launch(
        app: String, documents: [URL] = [], hidden: Bool = false, newInstance: Bool = false, freshState: Bool = false,
        waitForWindow: Duration? = nil, ledger: LedgerRecorder? = nil
    ) async throws -> AppInfo {
        let appURL = try Self.installedApp(app)
        let bundleID = Bundle(url: appURL)?.bundleIdentifier
        try ProtectedApps.check(bundleID: bundleID, action: "launch")
        for document in documents {
            guard document.isFileURL else { throw HostError.invalidArguments("\(document) is not a file; open URLs with URLOpener") }
            try protectedPaths.check(document.path, .read)
        }
        let before = Set(bundleID.map { RunningApps.running(bundleID: $0).map(\.processIdentifier) } ?? [])
        let joinsRunning = !before.isEmpty && !newInstance

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        configuration.createsNewApplicationInstance = newInstance
        configuration.hides = hidden && !joinsRunning
        if freshState { configuration.arguments = ["-ApplePersistenceIgnoreState", "YES"] }
        let windowsBefore = Set(before.flatMap { WindowServer.windows(of: $0).map(\.windowID) })

        let running: NSRunningApplication
        do {
            running = documents.isEmpty
                ? try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
                : try await NSWorkspace.shared.open(documents, withApplicationAt: appURL, configuration: configuration)
        } catch {
            throw HostError(.commandFailed, "Could not open \(app): \(error.localizedDescription)", details: ["app": .string(appURL.path)])
        }
        let pid = running.processIdentifier
        let launched = !before.contains(pid)
        if launched {
            ledger?.record(LedgerEntry(
                kind: .appLaunched,
                subject: ["pid": .number(Double(pid)), "bundle_id": bundleID.map(JSONValue.string) ?? .null, "path": .string(appURL.path),
                          "hidden": .bool(configuration.hides), "fresh_state": .bool(freshState)],
                undo: .quitApp(pid: pid, bundleID: bundleID), cleanupByDefault: true
            ))
        }
        dataLog.info("opened \(bundleID ?? appURL.lastPathComponent, privacy: .public) pid \(pid) launched \(launched)")

        var window: WindowInfo?
        if let deadline = waitForWindow {
            window = try await self.waitForWindow(pid: pid, timeout: deadline, excluding: launched ? [] : windowsBefore)
        }
        if !launched && !documents.isEmpty {
            ledger?.record(LedgerEntry(
                kind: .documentOpened,
                subject: ["pid": .number(Double(pid)), "documents": .array(documents.map { .string($0.path) })],
                undo: window.map { .closeWindow(pid: pid, windowID: $0.windowID, title: $0.title) }, cleanupByDefault: true
            ))
        }
        // A fresh lookup: the instance NSWorkspace returned keeps stale hidden and active flags in a process
        // without a main run loop.
        return RunningApps.info(pid) ?? RunningApps.info(running)
            ?? AppInfo(pid: pid, name: appURL.deletingPathExtension().lastPathComponent, bundleID: bundleID, bundlePath: appURL.path,
                       frontmost: false, hidden: configuration.hides)
    }

    /// Waits for the app to have a normal, document-sized window (on screen or not: a hidden app's windows
    /// count) that is not in `excluding`. The window server posts no public event when a window appears, and
    /// accessibility notifications need a permission this tier does not assume, so this checks window-server
    /// state every 50 ms until the deadline.
    public func waitForWindow(pid: Int32, timeout: Duration = .seconds(10), excluding: Set<UInt32> = []) async throws -> WindowInfo {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let window = WindowServer.windows(of: pid).first(where: { !excluding.contains($0.windowID) && Self.isDocumentSized($0) }) {
                return window
            }
            guard ProcessExit.isRunning(pid) else { throw HostError(.appNotRunning, "Process \(pid) is not running") }
            guard ContinuousClock.now < deadline else {
                throw HostError(.timeout, "Process \(pid) showed no window within \(timeout)", details: ["pid": .number(Double(pid))])
            }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { throw HostError(.cancelled, "Cancelled while waiting for a window") }
        }
    }

    static func isDocumentSized(_ window: WindowInfo) -> Bool {
        guard let bounds = window.bounds else { return false }
        return bounds.width >= 50 && bounds.height >= 50
    }
}
