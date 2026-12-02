import Foundation
import HostKit

/// Tripped once, by a cancel, a timeout or the kill switch, with the reason. Steps check it between actions;
/// handlers let long waits (input, approvals, settling) stop at once.
public final class CancellationToken: @unchecked Sendable {
    private struct State {
        var reason: HostError?
        var handlers: [@Sendable (HostError) -> Void] = []
    }

    private let state = Locked(State())

    public init() {}

    public var isCancelled: Bool { state.withLock { $0.reason != nil } }

    /// Why it was tripped: `cancelled`, `killed` or `timeout`.
    public var reason: HostError? { state.withLock { $0.reason } }

    /// Trip the token. The first reason wins; returns false when it was already tripped.
    @discardableResult
    public func cancel(_ reason: HostError) -> Bool {
        let handlers: [@Sendable (HostError) -> Void]? = state.withLock { state in
            guard state.reason == nil else { return nil }
            state.reason = reason
            defer { state.handlers.removeAll() }
            return state.handlers
        }
        guard let handlers else { return false }
        for handler in handlers { handler(reason) }
        return true
    }

    /// Call `handler` when tripped, or now if it already was.
    public func onCancel(_ handler: @escaping @Sendable (HostError) -> Void) {
        let tripped: HostError? = state.withLock { state in
            if state.reason == nil { state.handlers.append(handler) }
            return state.reason
        }
        if let tripped { handler(tripped) }
    }

    /// Throw the reason if tripped.
    public func check() throws {
        if let reason { throw reason }
    }
}
