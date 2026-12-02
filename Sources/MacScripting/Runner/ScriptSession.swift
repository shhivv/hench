import Carbon
import Foundation
import HostKit
import MacSystem

/// One script run's state, consulted by OSA's send and active procs on the worker thread.
///
/// Every Apple Event a script sends (AppleScript and JXA alike, scripting additions included) passes
/// through `send`, which is where the run's rules hold: it stops sending once the run is cancelled or past
/// its deadline, cuts each event's own timeout to the time left, re-addresses events for the pinned
/// app to the pinned process, refuses events to apps whose consent would prompt, and refuses the shell and
/// dialogs unless the policy allows them.
final class ScriptSession: @unchecked Sendable {
    enum Stop { case cancelled, timedOut }

    let policy: ScriptPolicy
    let deadline: DispatchTime
    let timeout: TimeInterval
    /// Events for the pinned app's bundle go to this process, whichever instance the script named.
    let pinnedPID: pid_t?
    let pinnedBundleID: String?

    private let lock = NSLock()
    private var stopReason: Stop?
    private var refusal: HostError?
    private var consentCache: [String: AutomationConsent.Status] = [:]
    private(set) var eventsSent = 0

    /// OSA's own send proc, which every event is handed on to.
    var defaultSend: OSASendUPP?
    var defaultSendRefCon: UnsafeMutableRawPointer?

    init(policy: ScriptPolicy, timeout: TimeInterval, pinnedPID: pid_t?, pinnedBundleID: String?) {
        self.policy = policy
        self.timeout = timeout
        self.deadline = .now() + timeout
        self.pinnedPID = pinnedPID
        self.pinnedBundleID = pinnedBundleID
    }

    var stopped: Stop? { lock.withLock { stopReason } }
    var refused: HostError? { lock.withLock { refusal } }

    func stop(_ reason: Stop) { lock.withLock { if stopReason == nil { stopReason = reason } } }
    func countEvent() { lock.withLock { eventsSent += 1 } }
    func refuse(_ error: HostError) { lock.withLock { if refusal == nil { refusal = error } } }

    var remaining: TimeInterval {
        let now = DispatchTime.now().uptimeNanoseconds
        guard deadline.uptimeNanoseconds > now else { return 0 }
        return TimeInterval(deadline.uptimeNanoseconds - now) / 1e9
    }

    /// An event's timeout in ticks, never past the run's deadline.
    func ticks(_ requested: Int32) -> Int32 {
        let left = Int32(min(remaining * 60, Double(Int32.max - 1)).rounded(.up))
        let bounded = max(1, left)
        return requested > 0 ? min(requested, bounded) : bounded
    }

    // MARK: The send proc

    func send(_ event: UnsafePointer<AppleEvent>, _ reply: UnsafeMutablePointer<AppleEvent>?, _ mode: AESendMode,
              _ priority: AESendPriority, _ timeout: Int32, _ idle: AEIdleUPP?, _ filter: AEFilterUPP?) -> OSErr {
        if let stop = stopped { return stop == .timedOut ? OSErr(errAETimeout) : OSErr(userCanceledErr) }
        guard remaining > 0 else {
            stop(.timedOut)
            return OSErr(errAETimeout)
        }
        let code = ScriptSession.code(event, keyEventClassAttr) + ScriptSession.code(event, keyEventIDAttr)
        let targetPID = ScriptSession.targetPID(event)

        if targetPID == getpid() {
            // Scripting additions run in this process through events to itself.
            if code == ScriptPolicy.shellCommand, !policy.allowShell {
                refuse(HostError(.policyDenied, "Scripts may not run do shell script here; use the host's shell tool, or allow_shell", details: ["event": .string(code)]))
                return OSErr(errAEEventNotPermitted)
            }
            if ScriptPolicy.interactiveCommands.contains(code), !policy.allowUserInteraction {
                refuse(HostError(.policyDenied, "Scripts may not show dialogs here (allow_user_interaction is off)", details: ["event": .string(code)]))
                return OSErr(errAEEventNotPermitted)
            }
            return forward(event, reply, mode, priority, ticks(timeout), idle, filter)
        }

        var destination = targetPID ?? ScriptSession.runningPID(bundleAddress: event)
        if let pinnedPID, let bundle = pinnedBundleID, destination != pinnedPID, ScriptSession.isInstance(of: bundle, pid: destination, event: event) {
            guard ScriptSession.isAlive(pinnedPID) else {
                refuse(HostError(.appNotRunning, "The app (pid \(pinnedPID)) has quit", details: ["pid": .number(Double(pinnedPID))]))
                return OSErr(procNotFound)
            }
            destination = pinnedPID
        }
        guard let destination else {
            if !policy.allowConsentPrompt {
                refuse(HostError(.appNotRunning, "The script addressed an app that is not running; open it first", details: ["event": .string(code)]))
                return OSErr(procNotFound)
            }
            return forward(event, reply, mode, priority, ticks(timeout), idle, filter)
        }
        if let blocked = consentError(pid: destination, event: event) {
            refuse(blocked)
            return OSErr(blocked.code == .appNotRunning ? procNotFound : errAEEventWouldRequireUserConsent)
        }
        guard destination != targetPID else { return forward(event, reply, mode, priority, ticks(timeout), idle, filter) }
        return readdressed(event, to: destination) { copy in forward(copy, reply, mode, priority, ticks(timeout), idle, filter) }
    }

    func forward(_ event: UnsafePointer<AppleEvent>, _ reply: UnsafeMutablePointer<AppleEvent>?, _ mode: AESendMode,
                 _ priority: AESendPriority, _ ticks: Int32, _ idle: AEIdleUPP?, _ filter: AEFilterUPP?) -> OSErr {
        countEvent()
        let result: OSErr
        if let defaultSend { result = defaultSend(event, reply, mode, priority, ticks, idle, filter, defaultSendRefCon) }
        else { result = OSErr(AESendMessage(event, reply, mode, Int(ticks))) }
        if result == OSErr(errAETimeout), remaining <= 0 { stop(.timedOut) }
        return result
    }

    func consentError(pid: pid_t, event: UnsafePointer<AppleEvent>) -> HostError? {
        guard !policy.allowConsentPrompt else { return nil }
        let eventClass = FourCC(rawValue: ScriptSession.rawCode(event, keyEventClassAttr))
        let eventID = FourCC(rawValue: ScriptSession.rawCode(event, keyEventIDAttr))
        let key = "\(pid)/\(eventClass.rawValue)/\(eventID.rawValue)"
        let status = lock.withLock { consentCache[key] } ?? {
            let status = AutomationConsent.status(address: NSAppleEventDescriptor(processIdentifier: pid), eventClass: eventClass, eventID: eventID, ask: false)
            lock.withLock { consentCache[key] = status }
            return status
        }()
        let name = RunningApps.app(pid)?.localizedName ?? "pid \(pid)"
        return AutomationConsent.error(for: status, target: name)
    }

    /// Calls `body` with a copy of the event addressed to `pid`.
    func readdressed(_ event: UnsafePointer<AppleEvent>, to pid: pid_t, _ body: (UnsafePointer<AppleEvent>) -> OSErr) -> OSErr {
        var copy = AEDesc()
        guard AEDuplicateDesc(event, &copy) == noErr else { return OSErr(errAEEventFailed) }
        defer { AEDisposeDesc(&copy) }
        let address = NSAppleEventDescriptor(processIdentifier: pid)
        guard let addressDesc = address.aeDesc, AEPutAttributeDesc(&copy, keyAddressAttr, addressDesc) == noErr else { return OSErr(errAEEventFailed) }
        return withUnsafePointer(to: &copy) { body($0) }
    }

    // MARK: Reading events

    static func rawCode(_ event: UnsafePointer<AppleEvent>, _ key: AEKeyword) -> UInt32 {
        var type = DescType(0)
        var value: UInt32 = 0
        var size = 0
        guard AEGetAttributePtr(event, key, DescType(typeType), &type, &value, 4, &size) == noErr else { return 0 }
        return value
    }

    static func code(_ event: UnsafePointer<AppleEvent>, _ key: AEKeyword) -> String { FourCC(rawValue: rawCode(event, key)).string }

    /// The address descriptor's process, when it names a running one.
    static func address(_ event: UnsafePointer<AppleEvent>) -> NSAppleEventDescriptor? {
        var address = AEDesc()
        guard AEGetAttributeDesc(event, keyAddressAttr, DescType(typeWildCard), &address) == noErr else { return nil }
        return NSAppleEventDescriptor(aeDescNoCopy: &address)
    }

    static func targetPID(_ event: UnsafePointer<AppleEvent>) -> pid_t? {
        guard let address = address(event), let pid = address.coerce(toDescriptorType: DescType(typeKernelProcessID)) else { return nil }
        var value: pid_t = 0
        guard pid.data.count == 4 else { return nil }
        (pid.data as NSData).getBytes(&value, length: 4)
        return value > 0 ? value : nil
    }

    /// Whether the event is meant for the pinned app: addressed to another instance, or to its bundle id.
    static func isInstance(of bundleID: String, pid: pid_t?, event: UnsafePointer<AppleEvent>) -> Bool {
        if let pid { return RunningApps.app(pid)?.bundleIdentifier == bundleID }
        guard let address = address(event), FourCC(rawValue: address.descriptorType) == "bund" else { return false }
        // Bundle id addresses hold UTF-8 bytes and do not coerce to text.
        return String(data: address.data, encoding: .utf8) == bundleID
    }

    /// A running instance of the app a bundle id address names (such addresses do not coerce to a pid).
    static func runningPID(bundleAddress event: UnsafePointer<AppleEvent>) -> pid_t? {
        guard let address = address(event), FourCC(rawValue: address.descriptorType) == "bund",
              let bundleID = String(data: address.data, encoding: .utf8) else { return nil }
        return RunningApps.running(bundleID: bundleID).first?.processIdentifier
    }

    /// Whether a process exists, for any process (NSRunningApplication only knows apps).
    static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }
}

/// OSA calls these C function pointers with the session as the reference constant.
let scriptSendProc: OSASendUPP = { event, reply, mode, priority, timeout, idle, filter, refCon in
    guard let event, let refCon else { return OSErr(errAEEventFailed) }
    let session = Unmanaged<ScriptSession>.fromOpaque(refCon).takeUnretainedValue()
    return session.send(event, reply, mode, priority, timeout, idle, filter)
}

/// AppleScript calls this between statements; returning an error stops the script. JXA does not call it
/// while JavaScript runs, so a JXA loop that sends no events can only be abandoned at the deadline.
let scriptActiveProc: OSAActiveUPP = { refCon in
    guard let refCon else { return OSErr(noErr) }
    let session = Unmanaged<ScriptSession>.fromOpaque(refCon).takeUnretainedValue()
    if session.stopped != nil { return OSErr(userCanceledErr) }
    if session.remaining <= 0 {
        session.stop(.timedOut)
        return OSErr(userCanceledErr)
    }
    return OSErr(noErr)
}
