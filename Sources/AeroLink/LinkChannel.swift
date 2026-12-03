import Foundation
import Network

/// How messages reach one phone: a WebSocket on this Mac's own listener (`DirectChannel`), or a session through the
/// relay (`RelaySession`). The link server treats both alike: the same authentication, the same requests. Used only on
/// the link server's queue.
protocol LinkChannel: AnyObject {
    /// Starts delivering the phone's messages (one JSON object each), and then, once, the end of the connection.
    func start(onMessage: @escaping (Data) -> Void, onClose: @escaping () -> Void)
    /// Sends one message. `acknowledged`: the completion waits until the phone has it, not just until it left this Mac,
    /// so a slow phone gets fewer live frames instead of a growing queue. The completion runs once in every case.
    func send(_ message: Data, acknowledged: Bool, completion: @escaping () -> Void)
    /// Ends the connection; `onClose` follows.
    func cancel()
}

/// A phone on the local network: WebSocket over TLS on this Mac's listener.
final class DirectChannel: LinkChannel {
    let connection: NWConnection
    private let queue: DispatchQueue
    private var cancelled = false
    private var onMessage: ((Data) -> Void)?
    private var onClose: (() -> Void)?

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func start(onMessage: @escaping (Data) -> Void, onClose: @escaping () -> Void) {
        self.onMessage = onMessage
        self.onClose = onClose
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.receive()
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, !self.cancelled else { return }
            if error != nil {
                self.cancel()
                return
            }
            if let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata,
               metadata.opcode == .close {
                self.cancel()
                return
            }
            if let data, !data.isEmpty { self.onMessage?(data) }
            if !self.cancelled { self.receive() }
        }
    }

    /// TCP's own flow control already holds back the completion for a slow phone, so `acknowledged` changes nothing here.
    func send(_ message: Data, acknowledged: Bool, completion: @escaping () -> Void) {
        guard !cancelled else {
            completion()
            return
        }
        let context = NWConnection.ContentContext(identifier: "message", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: message, contentContext: context, isComplete: true, completion: .contentProcessed { _ in completion() })
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        connection.cancel()
        finish()
    }

    private func finish() {
        cancelled = true
        let onClose = self.onClose
        self.onClose = nil
        onMessage = nil
        onClose?()
    }
}
