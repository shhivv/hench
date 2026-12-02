import CoreGraphics
import Foundation
import HostKit
import MacSystem
import os

/// Key focus lent to a background window for one batch of events, to be handed back.
struct FocusLoan: Equatable {
    let userPSN: PSN
    let userWindow: UInt32?
    let targetPSN: PSN
    let targetWindow: UInt32
    /// False when the user's front process is security UI (the lock screen): it is never sent focus records.
    var touchesUser = true
}

/// Where a batch of input events goes. The mechanism is reported in `ChannelUse`.
protocol EventPoster: AnyObject {
    /// "skylight" or "cgevent".
    var mechanism: String { get }
    func setField(_ event: CGEvent, _ field: UInt32, _ value: Int64) throws
    /// Makes `window` key inside its app without raising it; nil when the mechanism has no such thing.
    func borrowFocus(pid: pid_t, window: UInt32) throws -> FocusLoan?
    func restore(_ loan: FocusLoan?)
    /// Posts to the process, addressed to `window` at `point` (in the window's coordinates) when given.
    func post(_ event: CGEvent, to pid: pid_t, window: UInt32?, at point: CGPoint?, authenticate: Bool) throws
}

/// The window server's per-process posting with focus without raise: arc-cua's background input.
final class SkyLightPoster: EventPoster {
    let mechanism = "skylight"
    let userKeyWindow: (pid_t) -> UInt32?
    private static let logger = HostLog.logger("input")
    nonisolated(unsafe) private static var warnedAboutAuthentication = false

    init(userKeyWindow: @escaping (pid_t) -> UInt32?) throws {
        try SkyLight.ensureAvailable()
        self.userKeyWindow = userKeyWindow
    }

    func setField(_ event: CGEvent, _ field: UInt32, _ value: Int64) throws {
        try SkyLight.setField(event, field, value)
    }

    func borrowFocus(pid: pid_t, window: UInt32) throws -> FocusLoan? {
        let refused = HostError(.unsupportedAction, "The target window could not take background key focus",
                                details: ["window_id": .number(Double(window))])
        guard let user = try? SkyLight.frontProcess(), let target = try? SkyLight.process(owning: window, pid: pid) else { throw refused }
        let userPID = SkyLight.pid(of: user)
        let touchesUser = user != target && !(userPID.map(ProtectedProcesses.contains) ?? false)
        let previous = touchesUser ? userPID.flatMap(userKeyWindow) : nil
        if touchesUser { try SkyLight.send(SkyLight.focusRecord(window: window, focused: false), to: user) }
        guard try SkyLight.send(SkyLight.focusRecord(window: window, focused: true), to: target) else { throw refused }
        return FocusLoan(userPSN: user, userWindow: previous, targetPSN: target, targetWindow: window, touchesUser: touchesUser)
    }

    /// Hands key focus back to the user's window; without this their app stays in front but silently stops
    /// receiving their keystrokes.
    func restore(_ loan: FocusLoan?) {
        guard let loan, loan.userPSN != loan.targetPSN else { return }
        _ = try? SkyLight.send(SkyLight.focusRecord(window: loan.targetWindow, focused: false), to: loan.targetPSN)
        if loan.touchesUser, let window = loan.userWindow {
            _ = try? SkyLight.send(SkyLight.focusRecord(window: window, focused: true), to: loan.userPSN)
        }
    }

    func post(_ event: CGEvent, to pid: pid_t, window: UInt32?, at point: CGPoint?, authenticate: Bool) throws {
        if let window {
            for field in EventField.windowIDs { try SkyLight.setField(event, field, Int64(window)) }
            if let point { try SkyLight.setWindowLocation(event, point) }
        }
        try autoreleasepool {
            // The message is autoreleased; the pool keeps it alive until the event is posted.
            if authenticate {
                do { try SkyLight.attachAuthentication(event, pid: pid) } catch {
                    if !SkyLightPoster.warnedAboutAuthentication {
                        SkyLightPoster.warnedAboutAuthentication = true
                        SkyLightPoster.logger.info("Key events go without an authentication message: \(String(describing: error), privacy: .public)")
                    }
                }
            }
            try SkyLight.post(event, to: pid)
        }
    }
}

/// The public `CGEvent.postToPid`: no window addressing and no focus without raise. Used only when the
/// caller allows it, and reported as "cgevent" so it is never mistaken for the SkyLight path.
final class PublicPoster: EventPoster {
    let mechanism = "cgevent"

    func setField(_ event: CGEvent, _ field: UInt32, _ value: Int64) throws {
        guard let known = CGEventField(rawValue: field) else { return }
        event.setIntegerValueField(known, value: value)
    }

    func borrowFocus(pid: pid_t, window: UInt32) throws -> FocusLoan? { nil }
    func restore(_ loan: FocusLoan?) {}

    func post(_ event: CGEvent, to pid: pid_t, window: UInt32?, at point: CGPoint?, authenticate: Bool) throws {
        event.postToPid(pid)
    }
}
