import AppKit
import Foundation
import HostKit
import MacSystem
import OSAKit

/// Runs AppleScript and JXA, and sends single Apple Events, to a chosen app: with a timeout, cancellation
/// and silent consent checks, off the main thread on threads of its own (see `ScriptWorker` for why that is safe).
///
/// Targeting a pid pins the run to that process: events a script addresses to any instance of the same
/// app are re-addressed to it, since several instances of one app can run at once.
public final class AppleEventRunner: Sendable {
    /// The policy runs use unless a call passes its own.
    public let policy: ScriptPolicy
    let ledger: LedgerRecorder?

    /// Longest timeout a caller may ask for.
    public static let maxTimeout: TimeInterval = 600

    /// `ledger` receives `script_run` for runs that sent events and could change something.
    public init(policy: ScriptPolicy = ScriptPolicy(), ledger: LedgerRecorder? = nil) {
        self.policy = policy
        self.ledger = ledger
    }

    /// Runs AppleScript or JXA source. With a target, the app must be running and have consented first
    /// (System Events is started if needed); a pid target pins the script's events to that process.
    /// Results are named through the target's dictionary unless `naming` is given.
    public func run(_ source: String, language: ScriptLanguage = .appleScript, target: AETarget? = nil, timeout: TimeInterval = 30,
                    naming: TermNaming? = nil, policy: ScriptPolicy? = nil) async throws -> ScriptResult {
        let policy = policy ?? self.policy
        try AppleEventRunner.validate(timeout)
        let start = HostClock.nowMs()
        var pinnedPID: pid_t?
        if let target {
            let pid = try await prepare(target, eventClass: .wildcard, eventID: .wildcard, policy: policy)
            if case .pid = target { pinnedPID = pid }
        }
        let naming = naming ?? AppleEventRunner.naming(for: target)
        let session = ScriptSession(policy: policy, timeout: timeout, pinnedPID: pinnedPID, pinnedBundleID: target?.bundleID)
        let label = language.mechanism
        do {
            let value = try await ScriptWorker.run(session, label: label) {
                try ScriptExecution.execute(source, language: language, session: session, naming: naming)
            }
            finish(session, label: label, start: start, error: nil, subject: scriptSubject(source, language, target))
            return ScriptResult(value: value, channel: ChannelUse(.scripting, label), elapsedMs: HostClock.elapsedMs(since: start))
        } catch {
            let hostError = HostError.from(error)
            finish(session, label: label, start: start, error: hostError, subject: scriptSubject(source, language, target))
            throw hostError
        }
    }

    /// Sends one Apple Event and returns its direct result.
    public func send(_ request: AppleEventRequest, to target: AETarget, timeout: TimeInterval = 30, naming: TermNaming? = nil,
                     policy: ScriptPolicy? = nil) async throws -> ScriptResult {
        let policy = policy ?? self.policy
        try AppleEventRunner.validate(timeout)
        let start = HostClock.nowMs()
        let pid = try await prepare(target, eventClass: request.eventClass, eventID: request.eventID, policy: policy)
        let event = SendableDescriptor(try request.descriptor(target: NSAppleEventDescriptor(processIdentifier: pid)))
        let naming = naming ?? AppleEventRunner.naming(for: target)
        let session = ScriptSession(policy: policy, timeout: timeout, pinnedPID: pid, pinnedBundleID: target.bundleID)
        var subject: [String: JSONValue] = ["mechanism": "apple_event", "event": .string(request.code), "target": .string(target.description), "pid": .number(Double(pid))]
        if let name = request.name { subject["command"] = .string(name) }
        do {
            let value = try await ScriptWorker.run(session, label: "apple_event") {
                try ScriptExecution.send(event.value, session: session, naming: naming)
            }
            finish(session, label: "apple_event", start: start, error: nil, subject: request.readOnly ? nil : subject)
            return ScriptResult(value: value, channel: ChannelUse(.scripting, "apple_event"), elapsedMs: HostClock.elapsedMs(since: start))
        } catch {
            let hostError = HostError.from(error)
            finish(session, label: "apple_event", start: start, error: hostError, subject: request.readOnly ? nil : subject)
            throw hostError
        }
    }

    /// Calls a generated tool: builds its event from the arguments and sends it.
    public func call(_ tool: ScriptingTool, arguments: [String: JSONValue], dictionary: ScriptingDictionary, target: AETarget,
                     timeout: TimeInterval = 30, policy: ScriptPolicy? = nil) async throws -> ScriptResult {
        let request = try AppleEventBuilder(dictionary: dictionary).request(tool: tool, arguments: arguments)
        return try await send(request, to: target, timeout: timeout, naming: dictionary, policy: policy)
    }

    // MARK: Targets

    /// The running process events will reach, after checking consent for this event without prompting.
    func prepare(_ target: AETarget, eventClass: FourCC, eventID: FourCC, policy: ScriptPolicy) async throws -> pid_t {
        if target == .systemEvents, target.runningPID == nil { _ = try await launchSystemEvents() }
        guard let pid = target.runningPID else {
            throw HostError(.appNotRunning, "\(target) is not running", details: target.json.objectValue)
        }
        let status = AutomationConsent.status(for: .pid(pid), eventClass: eventClass, eventID: eventID)
        let name = RunningApps.app(pid)?.localizedName ?? target.description
        if let error = AutomationConsent.error(for: status, target: name, allowPrompt: policy.allowConsentPrompt) { throw error }
        return pid
    }

    /// Starts System Events, which quits itself when idle, hidden and without taking focus.
    func launchSystemEvents() async throws -> pid_t {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AETarget.systemEventsBundleID) else {
            throw HostError(.notFound, "System Events is not installed")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.hides = true
        configuration.promptsUserIfNeeded = false
        let pid: pid_t = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                if let app { continuation.resume(returning: app.processIdentifier) }
                else { continuation.resume(throwing: HostError(.appNotRunning, "System Events did not start: \(error?.localizedDescription ?? "unknown")")) }
            }
        }
        // It answers events only once it has finished launching; there is no notification to wait on here,
        // so poll briefly (at most 3 s).
        for _ in 0..<30 where !(RunningApps.app(pid)?.isFinishedLaunching ?? true) {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        ledger?.record(LedgerEntry(kind: .appLaunched, subject: ["bundle_id": .string(AETarget.systemEventsBundleID), "pid": .number(Double(pid))],
                                   undo: .quitApp(pid: pid, bundleID: AETarget.systemEventsBundleID), cleanupByDefault: true))
        return pid
    }

    /// The target app's dictionary for naming results, or the standard terms.
    static func naming(for target: AETarget?) -> TermNaming {
        guard let target else { return StandardTerms.shared }
        let url: URL?
        switch target {
        case .pid(let pid): url = RunningApps.app(pid)?.bundleURL
        case .bundleID(let id): url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        case .systemEvents: url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AETarget.systemEventsBundleID)
        }
        guard let url, let dictionary = try? DictionaryLoader.load(appURL: url) else { return StandardTerms.shared }
        return dictionary
    }

    static func validate(_ timeout: TimeInterval) throws {
        guard timeout > 0, timeout <= maxTimeout else { throw HostError.invalidArguments("timeout must be between 0 and \(Int(maxTimeout)) seconds") }
    }

    // MARK: Records

    func scriptSubject(_ source: String, _ language: ScriptLanguage, _ target: AETarget?) -> [String: JSONValue] {
        // The source may hold secrets, so the ledger keeps only its hash and length.
        ["mechanism": .string(language.mechanism), "target": .string(target?.description ?? "none"),
         "source_sha256": .string(HostHash.hex(source, length: 16)), "source_length": .number(Double(source.count))]
    }

    /// Logs the run and records it in the ledger when it reached an app (it may have changed something).
    func finish(_ session: ScriptSession, label: String, start: Double, error: HostError?, subject: [String: JSONValue]?) {
        let elapsed = HostClock.elapsedMs(since: start)
        if let error {
            HostLog.logger("scripting").info("\(label, privacy: .public) failed after \(elapsed, privacy: .public) ms: \(error.code.rawValue, privacy: .public)")
        } else {
            HostLog.logger("scripting").debug("\(label, privacy: .public) finished in \(elapsed, privacy: .public) ms")
        }
        guard let ledger, var subject, session.eventsSent > 0 else { return }
        subject["events_sent"] = .number(Double(session.eventsSent))
        if let error { subject["error"] = .string(error.code.rawValue) }
        ledger.record(LedgerEntry(kind: .scriptRun, subject: subject, undo: nil, cleanupByDefault: false))
    }
}

/// The blocking work, run on a worker thread.
enum ScriptExecution {
    static func execute(_ source: String, language: ScriptLanguage, session: ScriptSession, naming: TermNaming) throws -> JSONValue {
        guard let osaLanguage = OSALanguage(forName: language.osaName) else { throw HostError.unsupported("\(language.osaName) is not installed") }
        // A component instance of its own: never shared with another thread.
        let instance = OSALanguageInstance(language: osaLanguage)
        let component = instance.componentInstance
        var defaultSend: OSASendUPP?
        var defaultRefCon: UnsafeMutableRawPointer?
        OSAGetSendProc(component, &defaultSend, &defaultRefCon)
        session.defaultSend = defaultSend
        session.defaultSendRefCon = defaultRefCon
        let refCon = Unmanaged.passUnretained(session).toOpaque()
        guard OSASetSendProc(component, scriptSendProc, refCon) == noErr, OSASetActiveProc(component, scriptActiveProc, refCon) == noErr else {
            throw HostError.internalError("Could not attach to the \(language.osaName) component")
        }
        return try withExtendedLifetime(session) {
            let script = OSAScript(source: source, from: nil, languageInstance: instance, using: [])
            var error: NSDictionary?
            guard script.compileAndReturnError(&error) else { throw ScriptErrors.osa(error, phase: .compile, session: session, naming: naming) }
            guard let result = script.executeAndReturnError(&error) else { throw ScriptErrors.osa(error, phase: .run, session: session, naming: naming) }
            return DescriptorConverter(naming: naming).json(result)
        }
    }

    static func send(_ event: NSAppleEventDescriptor, session: ScriptSession, naming: TermNaming) throws -> JSONValue {
        // The target cannot show a dialog in reply unless the policy allows it (it gets errAENoUserInteraction instead).
        let options: NSAppleEventDescriptor.SendOptions = [.waitForReply, session.policy.allowUserInteraction ? .canInteract : .neverInteract]
        guard session.remaining > 0 else { throw HostError(.timeout, "No time left to send the event") }
        session.countEvent()
        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: options, timeout: session.remaining)
        } catch {
            throw ScriptErrors.send(error, session: session)
        }
        if let error = ScriptErrors.reply(reply, session: session, naming: naming) { throw error }
        guard let result = reply.paramDescriptor(forKeyword: FourCC.directObject.rawValue) else { return .null }
        return DescriptorConverter(naming: naming).json(result)
    }
}
