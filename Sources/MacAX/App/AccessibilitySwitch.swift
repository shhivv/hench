import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// Chromium-based apps build their accessibility tree only for assistive clients that ask. Electron and other
/// Chromium apps answer AXManualAccessibility; Chrome itself also needs AXEnhancedUserInterface.
extension AXApp {
    static let manualAccessibility = "AXManualAccessibility"
    static let enhancedUserInterface = "AXEnhancedUserInterface"
    /// arc-cua's advice when page content stays hidden: only relaunching with it exposes everything.
    static let forceAccessibility = "--force-renderer-accessibility"

    /// The switches this app needs, in the order they are set.
    var accessibilitySwitches: [String] {
        guard isChromium else { return [] }
        let chrome = (bundleID ?? "").hasPrefix("com.google.Chrome")
        return [Self.manualAccessibility] + (chrome ? [Self.enhancedUserInterface] : [])
    }

    /// Turn on the full accessibility tree of a Chromium-based app, recording each switch turned on in the ledger
    /// with an undo. Returns the switches turned on now; none for other apps or when already on.
    @discardableResult
    public func enableAccessibility(ledger: LedgerRecorder) throws -> [String] {
        try checkRunning()
        return try sync {
            var turnedOn: [String] = []
            for attribute in accessibilitySwitches where !enabledSwitches.contains(attribute) {
                let wasOn = AXCF.bool(element.quick(attribute)) == true
                let error = AXUIElementSetAttributeValue(element.raw, attribute as CFString, kCFBooleanTrue)
                guard error == .success else {
                    log.debug("\(attribute, privacy: .public) refused pid=\(self.pid, privacy: .public) error=\(error.rawValue, privacy: .public)")
                    continue
                }
                enabledSwitches.insert(attribute)
                if wasOn { continue }
                turnedOn.append(attribute)
                ledger.record(LedgerEntry(
                    kind: .accessibilityEnabled,
                    subject: ["pid": .number(Double(pid)), "app": .string(name), "attribute": .string(attribute)],
                    undo: .disableAccessibility(pid: pid, attribute: attribute),
                    cleanupByDefault: true
                ))
            }
            return turnedOn
        }
    }

    /// Turn a switch back off: the undo of `enableAccessibility`. An app that quit needs nothing undone.
    public static func disableAccessibility(pid: pid_t, attribute: String) throws {
        guard kill(pid, 0) == 0 || errno == EPERM else { return }
        let app = AXElement.application(pid)
        app.setMessagingTimeout(0.5)
        try app.write(attribute, kCFBooleanFalse)
        AXAppRegistry.shared.existing(pid)?.forget(attribute)
    }

    /// Chromium drops its tree again after a while; once switched on, it is asked again before each read.
    func reassertSwitches() {
        for attribute in enabledSwitches {
            AXUIElementSetAttributeValue(element.raw, attribute as CFString, kCFBooleanTrue)
        }
    }

    private func forget(_ attribute: String) {
        queue.async { self.enabledSwitches.remove(attribute) }
    }

    /// arc-cua's hint for a Chromium-based window that shows no page content.
    func relaunchHint(_ elements: [Element]) -> JSONValue? {
        guard isChromium, !elements.contains(where: { $0.role == "WebArea" }) else { return nil }
        return [
            "code": "relaunch_for_accessibility",
            "message": .string("\(name) is built on Chromium and shows its window's content to accessibility only when started with "
                + "\(Self.forceAccessibility). Quit it and start it again with that argument (open -a '\(name)' --args "
                + "\(Self.forceAccessibility)) to read and control its content, or use screenshot and click_at."),
            "args": [.string(Self.forceAccessibility)],
        ]
    }
}
