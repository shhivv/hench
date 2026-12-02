import ApplicationServices
import Foundation
import HostKit
import MacSystem

extension HostError.Code {
    /// arc-cua's code when an element does not offer the action asked of it (proposed for HostKit).
    public static let actionNotOffered: HostError.Code = "action_not_offered"
}

/// One action in one window: where input goes when accessibility cannot do the job.
struct Acting {
    let window: UInt32
    let state: WindowState
    let input: InputDelivering?
    let target: InputTarget

    init(pid: pid_t, window: UInt32, state: WindowState, input: InputDelivering?) {
        self.window = window
        self.state = state
        self.input = input
        target = InputTarget(pid: pid, windowID: window, windowBounds: WindowServer.window(window)?.bounds)
    }

    /// The input deliverer, or `unsupported_action` saying what needed it.
    func requireInput(_ purpose: String) throws -> InputDelivering {
        guard let input else { throw HostError.unsupported("\(purpose) needs input events, and none were offered") }
        return input
    }

    /// The element's centre now, in global points: the window may have moved since the snapshot.
    static func centre(of element: AXElement, for purpose: String) throws -> Point {
        let values = element.values(["AXPosition", "AXSize"])
        guard let bounds = AXCF.bounds(position: values["AXPosition"], size: values["AXSize"]) else {
            throw HostError.unsupported("\(purpose) requires resolvable screen position")
        }
        return bounds.center
    }
}

extension AXApp {
    /// Perform an accessibility action, with arc-cua's errors. A timeout means the action was delivered: see
    /// `pressDelivered`.
    func axAction(_ element: AXElement, _ action: String) throws {
        do {
            try pressDelivered(element, action)
        } catch let error as HostError where error.code != .staleState && error.code != .permissionDenied {
            throw HostError.unsupported("AX action \(action) failed (\(error.message))")
        }
    }

    /// The element's accessibility actions now.
    func liveActions(_ element: AXElement) -> Set<String> {
        element.setMessagingTimeout(timeout)
        return Set((try? element.actions().get()) ?? [])
    }

    /// A source for reads outside a walk.
    func reader() -> BatchedSource {
        BatchedSource(budget: ReadBudget(seconds: 5, messagingTimeout: timeout), timeout: timeout)
    }

    /// The element's value as a number, when it is one.
    static func number(_ element: AXElement) -> Double? {
        let value = element.quick("AXValue")
        return AXCF.number(value) ?? AXCF.string(value).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// A number as arc-cua prints one (Python's `:g`).
    static func show(_ number: Double) -> String {
        number.rounded() == number && abs(number) < 1e15 ? String(Int(number)) : String(number)
    }
}
