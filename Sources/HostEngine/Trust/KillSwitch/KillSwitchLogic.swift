import Foundation
import HostKit

/// The kill switch's decisions, free of any event source, so they can be tested with synthetic input.
struct KillSwitchLogic {
    static let modifierMask: KeyModifiers = [.shift, .control, .option, .command]

    var settings: KillSwitchSettings
    var armed = false
    var pauses = 0
    var resumedAtMs = -Double.infinity
    var lastTripAtMs = -Double.infinity

    init(settings: KillSwitchSettings) { self.settings = settings }

    mutating func decide(_ sample: InputSample) -> KillSwitchDecision {
        if sample.userData == InputMarker.userData { return .ignore(.ownInput) }
        // The hotkey is the user's explicit stop: it works while paused and when user-input stopping is off.
        if isHotkey(sample) { return tripUnlessDebounced(.hotkey, at: sample.atMs) }
        guard settings.onUserInput else { return .ignore(.disabled) }
        guard armed else { return .ignore(.disarmed) }
        guard pauses == 0 else { return .ignore(.paused) }
        if sample.atMs - resumedAtMs < settings.resumeGrace * 1000 { return .ignore(.grace) }
        if sample.kind == .mouseMoved, sample.travel < settings.minPointerTravel { return .ignore(.jitter) }
        if sample.kind == .other { return .ignore(.jitter) }
        return tripUnlessDebounced(.userInput, at: sample.atMs)
    }

    mutating func pause() { pauses += 1 }

    mutating func resume(at now: Double) {
        guard pauses > 0 else { return }
        pauses -= 1
        if pauses == 0 { resumedAtMs = now }
    }

    /// A manual trip, debounced like the rest.
    mutating func manualTrip(at now: Double) -> KillSwitchDecision { tripUnlessDebounced(.manual, at: now) }

    private func isHotkey(_ sample: InputSample) -> Bool {
        sample.kind == .keyDown && sample.keyCode == settings.hotkey.keyCode
            && sample.modifiers.intersection(Self.modifierMask) == settings.hotkey.modifiers
    }

    private mutating func tripUnlessDebounced(_ reason: KillSwitchTrip.Reason, at now: Double) -> KillSwitchDecision {
        if now - lastTripAtMs < settings.debounce * 1000 { return .ignore(.debounced) }
        lastTripAtMs = now
        return .trip(reason)
    }
}
