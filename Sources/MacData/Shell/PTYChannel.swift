import Darwin
import Foundation
import HostKit

/// The host's end of a pseudo-terminal: a reader thread that buffers output as it arrives, and a serial
/// queue for writes, resizes and the final close. The descriptor is closed on that queue only after the
/// reader has seen end of file, so no write or read can ever reach a reused descriptor number.
final class PTYChannel: @unchecked Sendable {
    static let tiocswinsz: UInt = 0x8008_7467  // _IOW('t', 103, struct winsize)

    let master: Int32
    let terminalPath: String
    let bufferLimit: Int

    private let lock = NSLock()
    private var buffer = Data()
    private var generation = 0
    private var eof = false
    private var masterClosed = false
    private var dropped = 0
    private var waiters: [ResumeOnce<Void>] = []
    private let queue: DispatchQueue

    init(bufferLimit: Int = 4 << 20) throws {
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else { throw POSIXFailure.error(errno, "Could not open a pseudo-terminal") }
        var name = [CChar](repeating: 0, count: 128)
        guard grantpt(master) == 0, unlockpt(master) == 0, ptsname_r(master, &name, name.count) == 0 else {
            let code = errno
            Darwin.close(master)
            throw POSIXFailure.error(code, "Could not set up the pseudo-terminal")
        }
        FD.setCloseOnExec(master)
        FD.setNoSigPipe(master)
        self.master = master
        self.terminalPath = String(cString: name)
        self.bufferLimit = bufferLimit
        self.queue = DispatchQueue(label: "MacData.pty.\(master)")
    }

    func startReading() {
        let thread = Thread { [self] in readUntilEOF() }
        thread.name = "MacData.pty reader"
        thread.start()
    }

    private func readUntilEOF() {
        var chunk = [UInt8](repeating: 0, count: 16384)
        while true {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(master, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            // 0 or EIO: every process holding the terminal side has gone.
            guard count > 0 else { break }
            let waiting: [ResumeOnce<Void>] = lock.withLock {
                buffer.append(contentsOf: chunk[0..<count])
                if buffer.count > bufferLimit {
                    let excess = buffer.count - bufferLimit
                    dropped += excess
                    buffer = Data(buffer.dropFirst(excess))
                }
                generation += 1
                defer { waiters = [] }
                return waiters
            }
            waiting.forEach { $0.resume(()) }
        }
        let waiting: [ResumeOnce<Void>] = lock.withLock {
            eof = true
            generation += 1
            defer { waiters = [] }
            return waiters
        }
        waiting.forEach { $0.resume(()) }
        queue.async { [self] in
            masterClosed = true
            Darwin.close(master)
        }
    }

    var reachedEOF: Bool { lock.withLock { eof } }

    /// Output dropped because the buffer filled before it was read.
    var droppedBytes: Int { lock.withLock { dropped } }

    /// Takes up to `max` buffered bytes.
    func take(max: Int) -> Data {
        lock.withLock {
            let taken = Data(buffer.prefix(max))
            buffer = Data(buffer.dropFirst(taken.count))
            return taken
        }
    }

    /// Takes everything up to and including the first occurrence of `needle`, if it is buffered.
    func take(through needle: Data) -> Data? {
        lock.withLock {
            guard let range = buffer.range(of: needle) else { return nil }
            let end = range.upperBound - buffer.startIndex
            let taken = Data(buffer.prefix(end))
            buffer = Data(buffer.dropFirst(end))
            return taken
        }
    }

    /// What is buffered now, without consuming it.
    func peek() -> Data { lock.withLock { buffer } }

    /// Waits until more output arrives or the terminal closes, or the timeout passes.
    func waitForOutput(timeout: Duration) async {
        let seen = lock.withLock { generation }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            let ready: Bool = lock.withLock {
                if generation != seen || eof { return true }
                waiters.append(once)
                return false
            }
            if ready { once.resume(()); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout.seconds) { once.resume(()) }
        }
    }

    /// Writes all of `data`, blocking the channel's queue while the child is not reading; the caller waits
    /// with a timeout instead.
    func write(_ data: Data, timeout: Duration) async throws {
        let result: Result<Void, HostError> = await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            queue.async { [self] in once.resume(writeAll(data)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout.seconds) {
                once.resume(.failure(HostError(.timeout, "The program did not read its input in time")))
            }
        }
        try result.get()
    }

    private func writeAll(_ data: Data) -> Result<Void, HostError> {
        guard !masterClosed else { return .failure(HostError(.appNotRunning, "The terminal has closed")) }
        var offset = 0
        while offset < data.count {
            let written = data.withUnsafeBytes { Darwin.write(master, $0.baseAddress! + offset, $0.count - offset) }
            if written > 0 { offset += written; continue }
            if written < 0 && errno == EINTR { continue }
            return .failure(POSIXFailure.error(errno, "Could not write to the terminal"))
        }
        return .success(())
    }

    /// Opens the terminal side without making it the host's controlling terminal. macOS accepts a window size
    /// only through that side, so the session holds one open across the spawn and resizes open one briefly.
    func openTerminal() throws -> Int32 {
        let fd = Darwin.open(terminalPath, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXFailure.error(errno, "Could not open \(terminalPath)") }
        FD.setCloseOnExec(fd)
        return fd
    }

    func resize(columns: Int, rows: Int, using terminal: Int32? = nil) throws {
        let failure: HostError? = queue.sync {
            guard !masterClosed else { return HostError(.appNotRunning, "The terminal has closed") }
            do {
                let fd = try terminal ?? openTerminal()
                defer { if terminal == nil { Darwin.close(fd) } }
                var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: columns), ws_xpixel: 0, ws_ypixel: 0)
                return ioctl(fd, Self.tiocswinsz, &size) == 0 ? nil : POSIXFailure.error(errno, "Could not resize the terminal")
            } catch {
                return HostError.from(error)
            }
        }
        if let failure { throw failure }
    }

    /// Hangs up the terminal for every process still holding it, so the reader reaches end of file.
    func revokeTerminal() { _ = revoke(terminalPath) }
}
