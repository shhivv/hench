import AppKit
import Foundation
import HostKit
import MacSystem

/// What opening a URL did.
public struct URLOpenResult: Codable, Hashable, Sendable {
    public var url: String
    public var handlerBundleID: String?
    public var handlerPID: Int32?
    public var handlerPath: String?
    /// The handler was not running and this call started it.
    public var launchedHandler: Bool
    /// The front window belonged to another process afterwards (some handlers bring themselves forward).
    public var frontmostChanged: Bool

    enum CodingKeys: String, CodingKey {
        case url
        case handlerBundleID = "handler_bundle_id", handlerPID = "handler_pid", handlerPath = "handler_path"
        case launchedHandler = "launched_handler", frontmostChanged = "frontmost_changed"
    }
}

/// Opens URLs in their handler (or a named app) without activating it. Each open is recorded as `.urlOpened`,
/// cleaned up by default with a `close_url` undo for whichever module can close it (a browser tab, through
/// scripting); a handler this call started is also recorded with a `.quitApp` undo.
public struct URLOpener: Sendable {
    /// Kind of the undo that closes what a URL opened. Arguments: url, bundle_id, pid.
    public static let closeURLUndo = "close_url"

    public let protectedPaths: ProtectedPaths

    public init(protectedPaths: ProtectedPaths = .standard) { self.protectedPaths = protectedPaths }

    /// Opens `url` in `appBundleID` (or the default handler), in the background unless `background` is false.
    public func open(_ url: URL, in appBundleID: String? = nil, background: Bool = true, ledger: LedgerRecorder? = nil) async throws -> URLOpenResult {
        guard let scheme = url.scheme, !scheme.isEmpty else { throw HostError.invalidArguments("\(url) has no scheme") }
        if url.isFileURL { try protectedPaths.check(url.path, .read) }
        let handlerURL: URL
        if let appBundleID {
            handlerURL = try AppLifecycle.installedApp(appBundleID)
        } else {
            guard let found = NSWorkspace.shared.urlForApplication(toOpen: url) else {
                throw HostError.notFound("No app handles \(scheme): URLs")
            }
            handlerURL = found
        }
        let handlerID = Bundle(url: handlerURL)?.bundleIdentifier
        try ProtectedApps.check(bundleID: handlerID, action: "open URLs in")

        let before = Set(handlerID.map { RunningApps.running(bundleID: $0).map(\.processIdentifier) } ?? [])
        let frontBefore = WindowServer.frontWindow()?.pid
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !background
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        let handler = try await Self.open(url, appURL: appBundleID == nil ? nil : handlerURL, configuration: configuration)

        let pid = handler?.processIdentifier
        let launched = pid.map { !before.contains($0) } ?? false
        if launched, let pid {
            ledger?.record(LedgerEntry(
                kind: .appLaunched, subject: ["pid": .number(Double(pid)), "bundle_id": handlerID.map(JSONValue.string) ?? .null, "for_url": true],
                undo: .quitApp(pid: pid, bundleID: handlerID), cleanupByDefault: true
            ))
        }
        var arguments: [String: JSONValue] = ["url": .string(url.absoluteString)]
        if let handlerID { arguments["bundle_id"] = .string(handlerID) }
        if let pid { arguments["pid"] = .number(Double(pid)) }
        ledger?.record(LedgerEntry(kind: .urlOpened, subject: arguments, undo: .custom(kind: Self.closeURLUndo, arguments: arguments), cleanupByDefault: true))
        return URLOpenResult(
            url: url.absoluteString, handlerBundleID: handlerID, handlerPID: pid, handlerPath: handlerURL.path, launchedHandler: launched,
            frontmostChanged: WindowServer.frontWindow()?.pid != frontBefore
        )
    }

    /// NSWorkspace's completion handler may report no app (the URL went to a helper); the async overload would
    /// not let that through.
    private static func open(_ url: URL, appURL: URL?, configuration: NSWorkspace.OpenConfiguration) async throws -> NSRunningApplication? {
        try await withCheckedThrowingContinuation { continuation in
            let done: @Sendable (NSRunningApplication?, Error?) -> Void = { app, error in
                if let error {
                    continuation.resume(throwing: HostError(.commandFailed, "Could not open \(url.absoluteString): \(error.localizedDescription)"))
                } else {
                    continuation.resume(returning: app)
                }
            }
            if let appURL {
                NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration, completionHandler: done)
            } else {
                NSWorkspace.shared.open(url, configuration: configuration, completionHandler: done)
            }
        }
    }
}
