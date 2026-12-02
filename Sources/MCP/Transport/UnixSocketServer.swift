import Darwin
import Foundation

/// Listens on a Unix domain socket and hands each authenticated connection to `onConnection`.
///
/// The socket lives in a directory only this user can enter (0700) and is itself 0600. A socket file left
/// behind by a server that died is removed; one a live server still answers on is not. Every peer's uid is
/// checked, and its code signature too when the policy names a requirement; a refused peer is logged and
/// dropped without a word.
public final class UnixSocketServer: @unchecked Sendable {
    /// Where the socket file lives.
    public let path: String
    /// Who may connect.
    public let policy: PeerPolicy
    private let onConnection: @Sendable (FileDescriptorTransport, PeerInfo) -> Void
    private let acceptQueue = DispatchQueue(label: "mcp.socket.accept")
    private let authQueue = DispatchQueue(label: "mcp.socket.auth", attributes: .concurrent)

    private struct State {
        var source: DispatchSourceRead?
        var inode: ino_t?
        var connections = NSHashTable<FileDescriptorTransport>.weakObjects()
    }
    private let state = Locked(State())

    public init(path: String, policy: PeerPolicy = .sameUser,
                onConnection: @escaping @Sendable (FileDescriptorTransport, PeerInfo) -> Void) {
        self.path = path
        self.policy = policy
        self.onConnection = onConnection
    }

    /// The default socket of the Third Hand host: `~/Library/Application Support/Third Hand/Host/mcp.sock`.
    public static var defaultPath: String {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Third Hand/Host/mcp.sock").path
    }

    /// Binds and starts accepting. Throws `addressInUse` when another server answers on the path.
    public func start() throws {
        try UnixSocket.preparePrivateDirectory((path as NSString).deletingLastPathComponent)
        try UnixSocket.removeStaleSocket(path)
        let fd = try UnixSocket.makeSocket()
        do {
            try UnixSocket.bind(fd, path)
            // The directory is already private, so the moment before chmod exposes nothing.
            guard chmod(path, 0o600) == 0 else { throw TransportError.lastError("chmod") }
            guard listen(fd, 32) == 0 else { throw TransportError.lastError("listen") }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        } catch {
            Darwin.close(fd)
            throw error
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptPending(fd) }
        source.setCancelHandler { Darwin.close(fd) }
        state.withLock {
            $0.source = source
            $0.inode = UnixSocket.inode(path)
        }
        source.resume()
        log.info("MCP socket listening at \(self.path, privacy: .public)")
    }

    /// Stops accepting, closes every connection and removes the socket file if it is still ours.
    public func stop() {
        let (source, inode, connections) = state.withLock { state -> (DispatchSourceRead?, ino_t?, [FileDescriptorTransport]) in
            defer {
                state.source = nil
                state.inode = nil
            }
            return (state.source, state.inode, state.connections.allObjects)
        }
        guard let source else { return }
        source.cancel()
        if let inode, UnixSocket.inode(path) == inode { unlink(path) }
        connections.forEach { $0.close() }
    }

    deinit { stop() }

    private func acceptPending(_ listener: Int32) {
        while true {
            let fd = accept(listener, nil, nil)
            if fd < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                if errno != EAGAIN && errno != EWOULDBLOCK { log.error("accept failed: \(errno)") }
                return
            }
            UnixSocket.configure(fd)
            // Signature checks can take milliseconds; keep them off the accept queue.
            authQueue.async { [weak self] in self?.admit(fd) }
        }
    }

    private func admit(_ fd: Int32) {
        let peer: PeerInfo
        do {
            peer = try PeerAuthenticator.peer(of: fd)
        } catch {
            log.error("Dropped an MCP connection whose credentials could not be read: \(String(describing: error), privacy: .public)")
            Darwin.close(fd)
            return
        }
        if let reason = PeerAuthenticator.refusal(of: peer, policy: policy) {
            log.error("Refused MCP peer pid \(peer.pid) uid \(peer.uid): \(reason, privacy: .public)")
            Darwin.close(fd)
            return
        }
        let transport = FileDescriptorTransport(readFD: fd, writeFD: fd, ownsDescriptors: true, label: "mcp.socket")
        let accepted = state.withLock { state -> Bool in
            guard state.source != nil else { return false }
            state.connections.add(transport)
            return true
        }
        guard accepted else { return transport.close() }
        log.info("MCP peer connected: pid \(peer.pid)")
        onConnection(transport, peer)
    }
}
