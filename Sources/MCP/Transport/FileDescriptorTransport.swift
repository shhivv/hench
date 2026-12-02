import Darwin
import Foundation

/// Messages over file descriptors: standard input and output, a pair of pipes, or a connected socket.
/// A thread reads; writes go through one serial queue, so concurrent senders never interleave lines.
public final class FileDescriptorTransport: Transport, @unchecked Sendable {
    /// Lines longer than this end the connection (64 MiB: room for a screenshot, not for a runaway peer).
    public static let defaultMaxLineBytes = 64 << 20

    public let incoming: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let readFD: Int32
    private let writeFD: Int32
    private let ownsDescriptors: Bool
    private let isSocket: Bool
    private let writeQueue: DispatchQueue
    private var writeOpen = true  // Only touched on writeQueue.

    private struct Lifecycle {
        var readerDone = false
        var closed = false
        var socketClosed = false
    }
    private let lifecycle = Locked(Lifecycle())

    /// `ownsDescriptors` closes them when the transport is done; standard input and output are never owned.
    public init(readFD: Int32, writeFD: Int32, ownsDescriptors: Bool, maxLineBytes: Int = defaultMaxLineBytes, label: String = "mcp") {
        self.readFD = readFD
        self.writeFD = writeFD
        self.ownsDescriptors = ownsDescriptors
        var info = stat()
        isSocket = fstat(writeFD, &info) == 0 && (info.st_mode & S_IFMT) == S_IFSOCK
        writeQueue = DispatchQueue(label: "\(label).write")
        (incoming, continuation) = AsyncStream<Data>.makeStream()
        if isSocket {
            var on: Int32 = 1
            setsockopt(writeFD, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        } else {
            FileDescriptorTransport.ignoreBrokenPipes
        }
        let thread = Thread { [self] in readLoop(maxLineBytes: maxLineBytes) }
        thread.name = "\(label).read"
        thread.start()
    }

    /// Standard input and output. With `isolatingStdout`, file descriptor 1 is pointed at standard error and the
    /// protocol writes to a private copy, so a stray `print` anywhere in the process cannot corrupt the stream.
    public static func standardIO(isolatingStdout: Bool = true) -> FileDescriptorTransport {
        var output = STDOUT_FILENO
        if isolatingStdout {
            let copy = dup(STDOUT_FILENO)
            if copy >= 0, dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 {
                _ = fcntl(copy, F_SETFD, FD_CLOEXEC)
                output = copy
            }
        }
        return FileDescriptorTransport(readFD: STDIN_FILENO, writeFD: output, ownsDescriptors: false, label: "mcp.stdio")
    }

    /// A peer that vanished must show up as a failed write (EPIPE), not kill the process with SIGPIPE.
    private static let ignoreBrokenPipes: Void = { signal(SIGPIPE, SIG_IGN) }()

    public func send(_ message: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            writeQueue.async { [self] in
                guard writeOpen else { return done.resume(throwing: TransportError.closed) }
                var line = message
                line.append(0x0A)
                if let error = writeAll(line) {
                    writeOpen = false
                    done.resume(throwing: error)
                } else {
                    done.resume()
                }
            }
        }
    }

    public func closeWrite() {
        writeQueue.async { [self] in shutWriteSide() }
    }

    public func close() {
        let first = lifecycle.withLock { state -> Bool in
            defer { state.closed = true }
            return !state.closed
        }
        guard first else { return }
        continuation.finish()
        // Queued writes go out first, then the reader is woken by the shutdown.
        writeQueue.async { [self] in
            shutWriteSide()
            if isSocket { shutdown(readFD, SHUT_RDWR) }
            closeSocketIfDone()
        }
    }

    // MARK: Private

    private func readLoop(maxLineBytes: Int) {
        var splitter = LineSplitter(maxLineBytes: maxLineBytes)
        let size = 64 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 1)
        defer { buffer.deallocate() }
        reading: while true {
            let count = read(readFD, buffer, size)
            if count > 0 {
                do {
                    for line in try splitter.append(UnsafeRawBufferPointer(start: buffer, count: count)) { continuation.yield(line) }
                } catch {
                    log.error("Closing a connection whose line passed \(maxLineBytes) bytes")
                    break reading
                }
            } else if count == 0 {
                if let last = splitter.finish() { continuation.yield(last) }
                break
            } else if errno != EINTR {
                break
            }
        }
        continuation.finish()
        lifecycle.withLock { $0.readerDone = true }
        if isSocket {
            writeQueue.async { [self] in closeSocketIfDone() }
        } else if ownsDescriptors {
            Darwin.close(readFD)
        }
    }

    /// On writeQueue.
    private func shutWriteSide() {
        guard writeOpen else { return }
        writeOpen = false
        if isSocket { shutdown(writeFD, SHUT_WR) }
        else if ownsDescriptors { Darwin.close(writeFD) }
    }

    /// On writeQueue. A socket's one descriptor is closed only after both the reader and the owner are done with
    /// it, so its number cannot be reused while a write or read still refers to it.
    private func closeSocketIfDone() {
        guard isSocket, ownsDescriptors else { return }
        let close = lifecycle.withLock { state -> Bool in
            guard state.readerDone, state.closed, !state.socketClosed else { return false }
            state.socketClosed = true
            return true
        }
        if close { Darwin.close(readFD) }
    }

    /// On writeQueue.
    private func writeAll(_ data: Data) -> TransportError? {
        data.withUnsafeBytes { raw -> TransportError? in
            guard let base = raw.baseAddress else { return nil }
            var offset = 0
            while offset < raw.count {
                let written = write(writeFD, base + offset, raw.count - offset)
                if written > 0 { offset += written }
                else if written < 0, errno == EINTR { continue }
                else { return written < 0 ? .lastError("write") : .closed }
            }
            return nil
        }
    }
}
