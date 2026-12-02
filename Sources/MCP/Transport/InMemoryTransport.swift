import Foundation

/// One end of an in-process connection, for tests: what one end sends, the other receives as a line.
public final class InMemoryTransport: Transport, @unchecked Sendable {
    public let incoming: AsyncStream<Data>
    private let inbox: AsyncStream<Data>.Continuation
    private let peer = Locked<InMemoryTransport?>(nil)
    private let sending = Locked(true)
    private let receiving = Locked(true)

    private init() {
        (incoming, inbox) = AsyncStream<Data>.makeStream()
    }

    /// Two connected ends.
    public static func pair() -> (InMemoryTransport, InMemoryTransport) {
        let a = InMemoryTransport()
        let b = InMemoryTransport()
        a.peer.withLock { $0 = b }
        b.peer.withLock { $0 = a }
        return (a, b)
    }

    public func send(_ message: Data) async throws {
        guard sending.current, let peer = peer.current, peer.receiving.current else { throw TransportError.closed }
        peer.inbox.yield(message)
    }

    public func closeWrite() {
        sending.withLock { $0 = false }
        peer.current?.inbox.finish()
    }

    public func close() {
        closeWrite()
        receiving.withLock { $0 = false }
        inbox.finish()
        // Break the reference cycle between the two ends.
        peer.withLock { $0 = nil }
    }
}
