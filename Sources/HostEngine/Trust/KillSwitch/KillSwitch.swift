import CoreGraphics
import Foundation
import HostKit

/// Stops the host when the user takes over: a global hotkey, or any local keyboard or mouse input while tasks
/// run. The host's own input carries `InputMarker.userData` and is ignored. A trip calls every handler, so
/// the task manager can cancel what is running.
public final class KillSwitch: @unchecked Sendable {
    /// How the switch watches for input.
    public enum Mode: String, Sendable {
        case off
        /// A listen-only CGEventTap: sees each event and its marker.
        case eventTap = "event_tap"
        /// Polling HID idle time: works without Input Monitoring, cannot see markers.
        case polling
    }

    private let logic: Locked<KillSwitchLogic>
    private let handlers = Locked<[UUID: @Sendable (KillSwitchTrip) -> Void]>([:])
    private let monitor = Locked<(mode: Mode, source: InputMonitor?)>((.off, nil))
    private let handlerQueue = DispatchQueue(label: "com.thirdhand.host.kill-switch-handlers")
    private let log = HostLog.logger("engine")

    /// A switch that is stopped and disarmed until `start` and `setArmed`.
    public init(settings: KillSwitchSettings = KillSwitchSettings()) {
        logic = Locked(KillSwitchLogic(settings: settings))
    }

    /// A switch using the config's hotkey and `KillSwitchOnUserInput`.
    public convenience init(config: HostConfig) {
        self.init(settings: KillSwitchSettings(config: config))
    }

    deinit { monitor.current.source?.stop() }

    // MARK: Handlers

    /// Called (on a private queue) every time the switch trips. Returns an id for `removeHandler`.
    @discardableResult
    public func onTrip(_ handler: @escaping @Sendable (KillSwitchTrip) -> Void) -> UUID {
        let id = UUID()
        handlers.withLock { $0[id] = handler }
        return id
    }

    /// Stop calling the handler `onTrip` returned this id for.
    public func removeHandler(_ id: UUID) {
        handlers.withLock { $0[id] = nil }
    }

    // MARK: Control

    /// Armed while tasks run; disarmed, only the hotkey trips it.
    public func setArmed(_ armed: Bool) {
        logic.withLock { $0.armed = armed }
    }

    /// Ignore user input until the returned pause is resumed (a step is using foreground input on purpose).
    /// Pauses nest; the hotkey still works.
    public func pause() -> KillSwitchPause {
        logic.withLock { $0.pause() }
        return KillSwitchPause { [weak self] in self?.logic.withLock { $0.resume(at: HostClock.nowMs()) } }
    }

    /// Run `body` with the kill switch paused, resuming even if it throws.
    public func whilePaused<T>(_ body: () async throws -> T) async rethrows -> T {
        let pause = self.pause()
        defer { pause.resume() }
        return try await body()
    }

    /// Change the hotkey or user-input setting (settings changed).
    public func update(_ settings: KillSwitchSettings) {
        logic.withLock { $0.settings = settings }
    }

    /// Trip by hand, as a stop button does.
    public func trip() {
        if case .trip(let reason) = logic.withLock({ $0.manualTrip(at: HostClock.nowMs()) }) { fire(KillSwitchTrip(reason: reason)) }
    }

    /// Feed one input sample through the rules; trips if they say so. Monitors and tests call this.
    @discardableResult
    public func handle(_ sample: InputSample) -> KillSwitchDecision {
        let decision = logic.withLock { $0.decide(sample) }
        if case .trip(let reason) = decision { fire(KillSwitchTrip(reason: reason, input: sample.kind.rawValue)) }
        return decision
    }

    private func fire(_ trip: KillSwitchTrip) {
        log.notice("Kill switch tripped: \(trip.reason.rawValue, privacy: .public)")
        let current = handlers.withLock { Array($0.values) }
        handlerQueue.async { for handler in current { handler(trip) } }
    }

    // MARK: Watching input

    /// Start watching: an event tap when Input Monitoring is granted, else idle polling. Never prompts.
    @discardableResult
    public func start(allowPolling: Bool = true) -> Mode {
        stop()
        let onSample: (InputSample) -> Void = { [weak self] sample in self?.handle(sample) }
        if let tap = EventTapMonitor.start(onSample: onSample) {
            monitor.withLock { $0 = (.eventTap, tap) }
        } else if allowPolling {
            monitor.withLock { $0 = (.polling, IdlePollMonitor(onSample: onSample)) }
        }
        let mode = self.mode
        log.info("Kill switch watching input by \(mode.rawValue, privacy: .public)")
        return mode
    }

    /// Stop watching input. Handlers stay registered.
    public func stop() {
        let source = monitor.withLock { state -> InputMonitor? in
            defer { state = (.off, nil) }
            return state.source
        }
        source?.stop()
    }

    public var mode: Mode { monitor.withLock { $0.mode } }

    /// For `status`: how the switch watches, whether it is armed or paused, and whether the hotkey can be seen.
    public var status: JSONValue {
        let mode = self.mode
        return logic.withLock { logic in
            [
                "mode": .string(mode.rawValue),
                "armed": .bool(logic.armed),
                "paused": .bool(logic.pauses > 0),
                "on_user_input": .bool(logic.settings.onUserInput),
                "hotkey": .string(logic.settings.hotkey.description),
                // Polling cannot tell keys apart; there, any input (the hotkey included) trips the switch.
                "hotkey_available": .bool(mode == .eventTap || (mode == .polling && logic.settings.onUserInput)),
            ]
        }
    }
}

/// A pause of the kill switch. Resume it once; resuming again does nothing, and it resumes when released.
public final class KillSwitchPause: @unchecked Sendable {
    private let resumed = Locked(false)
    private let action: () -> Void

    init(_ action: @escaping () -> Void) { self.action = action }

    /// End this pause.
    public func resume() {
        let first = resumed.withLock { done -> Bool in
            defer { done = true }
            return !done
        }
        if first { action() }
    }

    deinit { resume() }
}
