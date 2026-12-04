import AeroLink
import Foundation
import os
import Security
import ServiceManagement

// Keeping the computer awake with its lid closed (docs/aero-link.md, "Lid closed").
//
// Closing a laptop's lid puts it to sleep whatever power assertions apps hold; only `pmset -a disablesleep 1`, which
// needs root, keeps it awake. So Hench's own binary also runs as a small LaunchDaemon (`Hench --lid-helper`, registered
// with SMAppService from Contents/Library/LaunchDaemons and allowed once by the person in System Settings › Login
// Items) that does one thing: turns system sleep off while the app asks it to, and back on otherwise. It takes no
// paths, commands or arguments, answers only a process signed exactly like itself, turns sleep back on when it starts,
// when the app's connection ends (quit, crash), and when the app stops checking in.

/// What the app asks the helper, over XPC.
@objc protocol LidHelperXPC {
    /// Keeps the computer awake, lid closed or not, until `release` or until the app stops checking in. The reply is
    /// nil, or why it couldn't.
    func hold(reply: @escaping (String?) -> Void)
    /// Still wanted: true while the helper is keeping the computer awake for this connection.
    func checkIn(reply: @escaping (Bool) -> Void)
    /// Lets the computer sleep again.
    func release(reply: @escaping (String?) -> Void)
}

enum LidHelperNames {
    /// The launchd label and Mach service of the helper.
    static let label = "com.getaero.app.lid"
    /// Its property list in Contents/Library/LaunchDaemons.
    static let plist = "com.getaero.app.lid.plist"
    /// The argument that runs the binary as the helper.
    static let argument = "--lid-helper"
    /// A connection that hasn't checked in for this long no longer keeps the computer awake.
    static let deadline: TimeInterval = 150
}

// MARK: - The helper (root)

/// The root side. Runs until launchd stops it.
final class LidHelperDaemon: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private static let log = os.Logger(subsystem: "com.getaero.app", category: "lid-helper")
    private let queue = DispatchQueue(label: "com.getaero.app.lid")
    /// When each holding connection last checked in.
    private var holders: [ObjectIdentifier: Date] = [:]
    private var asleepDisabled = false
    private var sweep: DispatchSourceTimer?

    static func run() -> Never {
        let daemon = LidHelperDaemon()
        // Whatever an earlier run left: sleep as usual until the app asks.
        daemon.queue.sync { daemon.setSleepDisabled(false, force: true) }
        let listener = NSXPCListener(machServiceName: LidHelperNames.label)
        guard let requirement = Self.ownRequirement() else {
            log.error("Can't read this binary's own signature, so no one may connect")
            exit(1)
        }
        // Only a process signed exactly like this one (the Hench app: the same binary) may connect.
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.delegate = daemon
        listener.resume()
        daemon.startSweep()
        log.info("Ready")
        dispatchMain()
    }

    /// The designated requirement this binary is signed with.
    static func ownRequirement() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return nil }
        return text as String
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: LidHelperXPC.self)
        connection.exportedObject = LidHelperSession(daemon: self, connection: ObjectIdentifier(connection))
        let id = ObjectIdentifier(connection)
        connection.invalidationHandler = { [weak self] in self?.drop(id, why: "the app's connection ended") }
        connection.interruptionHandler = { [weak self] in self?.drop(id, why: "the app's connection was interrupted") }
        connection.resume()
        return true
    }

    fileprivate func hold(_ id: ObjectIdentifier) -> String? {
        queue.sync {
            holders[id] = Date()
            return setSleepDisabled(true) ? nil : "pmset didn't turn sleep off"
        }
    }

    fileprivate func checkIn(_ id: ObjectIdentifier) -> Bool {
        queue.sync {
            guard holders[id] != nil, asleepDisabled else { return false }
            holders[id] = Date()
            return true
        }
    }

    fileprivate func release(_ id: ObjectIdentifier) -> String? {
        queue.sync {
            holders[id] = nil
            return holders.isEmpty ? (setSleepDisabled(false) ? nil : "pmset didn't turn sleep back on") : nil
        }
    }

    private func drop(_ id: ObjectIdentifier, why: String) {
        queue.async {
            guard self.holders.removeValue(forKey: id) != nil else { return }
            Self.log.info("Sleep back on: \(why, privacy: .public)")
            if self.holders.isEmpty { _ = self.setSleepDisabled(false) }
        }
    }

    /// Every half minute, forgets connections that stopped checking in (an app that hangs keeps its connection).
    private func startSweep() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 30, repeating: 30)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Date()
            let stale = self.holders.filter { now.timeIntervalSince($0.value) > LidHelperNames.deadline }.map(\.key)
            guard !stale.isEmpty else { return }
            for id in stale { self.holders[id] = nil }
            Self.log.info("Sleep back on: the app stopped checking in")
            if self.holders.isEmpty { _ = self.setSleepDisabled(false) }
        }
        timer.resume()
        sweep = timer
    }

    /// `pmset -a disablesleep 1|0`. On the queue.
    @discardableResult
    private func setSleepDisabled(_ disabled: Bool, force: Bool = false) -> Bool {
        if !force, disabled == asleepDisabled { return true }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-a", "disablesleep", disabled ? "1" : "0"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            Self.log.error("pmset didn't run: \(error.localizedDescription, privacy: .public)")
            return false
        }
        guard process.terminationStatus == 0 else {
            Self.log.error("pmset failed: \(process.terminationStatus)")
            return false
        }
        asleepDisabled = disabled
        Self.log.info("\(disabled ? "Sleep off: the lid can close" : "Sleep on", privacy: .public)")
        return true
    }
}

/// One app connection's view of the helper.
private final class LidHelperSession: NSObject, LidHelperXPC, @unchecked Sendable {
    private weak var daemon: LidHelperDaemon?
    private let connection: ObjectIdentifier

    init(daemon: LidHelperDaemon, connection: ObjectIdentifier) {
        self.daemon = daemon
        self.connection = connection
    }

    func hold(reply: @escaping (String?) -> Void) { reply(daemon?.hold(connection) ?? "The helper is stopping") }
    func checkIn(reply: @escaping (Bool) -> Void) { reply(daemon?.checkIn(connection) ?? false) }
    func release(reply: @escaping (String?) -> Void) { reply(daemon?.release(connection)) }
}

// MARK: - The app's side

/// The app's way to the helper: setting it up with SMAppService, and asking it over XPC. A `LidKeeper` for `LidAwake`.
final class LidHelperClient: LidKeeper, @unchecked Sendable {
    static let shared = LidHelperClient()

    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var service: SMAppService { SMAppService.daemon(plistName: LidHelperNames.plist) }

    /// Where setting the helper up stands.
    var setup: LidSetup {
        switch service.status {
        case .enabled: return .ready
        case .requiresApproval: return .needsApproval
        case .notFound: return .missing
        default: return .off
        }
    }

    /// Asks macOS to run the helper: the person then allows it in System Settings › Login Items (opened for them).
    func register() throws -> LidSetup {
        do {
            try service.register()
        } catch {
            // Registered already (or waiting for approval): the status says which.
            if setup == .off || setup == .missing { throw error }
        }
        if setup == .needsApproval { SMAppService.openSystemSettingsLoginItems() }
        return setup
    }

    /// Stops the helper running (after letting the computer sleep again).
    func unregister() async {
        await release()
        drop()
        try? await service.unregister()
    }

    func hold() async -> String? {
        guard setup == .ready else { return "The helper isn't allowed to run yet" }
        return await call(fallback: Optional("The helper didn't answer")) { proxy, reply in proxy.hold { reply($0) } }
    }

    func checkIn() async -> Bool {
        guard setup == .ready else { return false }
        return await call(fallback: false) { proxy, reply in proxy.checkIn { reply($0) } }
    }

    func release() async {
        guard setup == .ready, lock.withLock({ connection != nil }) else { return }
        _ = await call(fallback: nil as String?) { proxy, reply in proxy.release { reply($0) } }
    }

    /// One call, answered once: by the helper, by an error, or after ten seconds.
    private func call<Value: Sendable>(fallback: Value,
                                       _ body: @escaping (LidHelperXPC, @escaping @Sendable (Value) -> Void) -> Void) async -> Value {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
            let once = Once()
            let finish: @Sendable (Value) -> Void = { value in if once.first() { continuation.resume(returning: value) } }
            let proxy = connect().remoteObjectProxyWithErrorHandler { [weak self] _ in
                self?.drop()
                finish(fallback)
            }
            guard let helper = proxy as? LidHelperXPC else { return finish(fallback) }
            body(helper, finish)
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { finish(fallback) }
        }
    }

    private func connect() -> NSXPCConnection {
        lock.withLock {
            if let connection { return connection }
            let made = NSXPCConnection(machServiceName: LidHelperNames.label, options: .privileged)
            made.remoteObjectInterface = NSXPCInterface(with: LidHelperXPC.self)
            // Only the helper signed exactly like this app.
            if let requirement = LidHelperDaemon.ownRequirement() { made.setCodeSigningRequirement(requirement) }
            made.invalidationHandler = { [weak self] in self?.forget(made) }
            made.resume()
            connection = made
            return made
        }
    }

    private func forget(_ gone: NSXPCConnection) {
        lock.withLock { if connection === gone { connection = nil } }
    }

    private func drop() {
        let gone = lock.withLock { () -> NSXPCConnection? in
            defer { connection = nil }
            return connection
        }
        gone?.invalidate()
    }
}

/// True the first time only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
}
