import Darwin
import Foundation

/// Output kept from one stream: the first `limit` bytes, and how many there were in all.
struct CapturedOutput {
    var data = Data()
    var totalBytes = 0
    var limit: Int

    var truncated: Bool { totalBytes > data.count }

    mutating func append(_ bytes: UnsafeRawBufferPointer) {
        totalBytes += bytes.count
        let room = limit - data.count
        if room > 0 { data.append(contentsOf: bytes.prefix(room)) }
    }
}

/// Watches one child until it and its process group are gone, on one thread with one kqueue: drains stdout
/// and stderr (past the limit too, so the child never blocks), feeds stdin, ends the group on timeout or
/// cancellation (SIGTERM, then SIGKILL after a grace period), and ends members left behind when the leader
/// exits. The leader stays unreaped until the end, which keeps its process group id from being reused.
final class ProcessSupervisor: @unchecked Sendable {
    struct Options {
        var timeout: Double?
        var outputLimit: Int
        /// Seconds between SIGTERM and SIGKILL.
        var killGrace: Double = 2
        /// Seconds to wait, once the leader has exited, for descendants holding the output pipes.
        var linger: Double = 0.5
    }

    struct Outcome {
        var waitStatus: Int32 = 0
        var stdout: CapturedOutput
        var stderr: CapturedOutput
        var timedOut = false
        var cancelled = false
        /// Group members still running after the leader exited, which the supervisor ended.
        var stragglers = 0
    }

    private enum Timer: UInt { case deadline = 1, escalate, linger, abandon }
    private static let cancelIdent: UInt = 99

    private let pid: pid_t
    private let kq: Int32
    private let lock = NSLock()
    private var closed = false
    private let options: Options
    private var outputs: [Int32: CapturedOutput]
    private let stdoutFD: Int32
    private let stderrFD: Int32
    private var stdinFD: Int32?
    private var input: Data
    private var inputOffset = 0

    init(pid: pid_t, stdout: Int32, stderr: Int32, stdin: Int32?, input: Data, options: Options) {
        self.pid = pid
        self.options = options
        self.stdoutFD = stdout
        self.stderrFD = stderr
        self.stdinFD = stdin
        self.input = input
        outputs = [stdout: CapturedOutput(limit: options.outputLimit), stderr: CapturedOutput(limit: options.outputLimit)]
        kq = kqueue()
        // Registered up front so `cancel()` works even before `run()` starts.
        change(Self.cancelIdent, EVFILT_USER, EV_ADD | EV_CLEAR)
    }

    /// Ends the run as cancelled. Safe from any thread, before or during `run()`.
    func cancel() {
        // Under the lock: once `run()` closes the kqueue, its descriptor number may belong to another one.
        lock.withLock {
            if !closed { change(Self.cancelIdent, EVFILT_USER, 0, fflags: UInt32(NOTE_TRIGGER)) }
        }
    }

    /// Blocks until the child and its group are gone.
    func run() -> Outcome {
        var outcome = Outcome(stdout: CapturedOutput(limit: options.outputLimit), stderr: CapturedOutput(limit: options.outputLimit))
        var openReads: Set<Int32> = [stdoutFD, stderrFD]
        for fd in openReads {
            FD.setNonBlocking(fd)
            change(UInt(fd), EVFILT_READ, EV_ADD)
        }
        if let fd = stdinFD {
            FD.setNonBlocking(fd)
            FD.setNoSigPipe(fd)
            if input.isEmpty { closeStdin() } else { change(UInt(fd), EVFILT_WRITE, EV_ADD) }
        }
        // Registration fails when the leader has already exited; that is the exit event.
        var leaderExited = !change(UInt(pid), EVFILT_PROC, EV_ADD | EV_ONESHOT, fflags: NOTE_EXIT)
        if let timeout = options.timeout { arm(.deadline, seconds: timeout) }

        var terminating = false
        var abandoned = false
        func beginTermination() {
            guard !terminating else { return }
            terminating = true
            ProcessGroup.signal(pid, SIGTERM)
            arm(.escalate, seconds: options.killGrace)
        }

        var events = Array(repeating: kevent(), count: 8)
        while !(leaderExited && openReads.isEmpty) && !abandoned {
            let count = kevent(kq, nil, 0, &events, Int32(events.count), nil)
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            for event in events.prefix(Int(count)) {
                switch Int32(event.filter) {
                case EVFILT_READ:
                    let fd = Int32(event.ident)
                    if drain(fd) {
                        close(fd)
                        openReads.remove(fd)
                    }
                case EVFILT_WRITE:
                    feedStdin()
                case EVFILT_PROC:
                    leaderExited = true
                    if !openReads.isEmpty { arm(.linger, seconds: options.linger) }
                case EVFILT_TIMER:
                    switch Timer(rawValue: event.ident) {
                    case .deadline:
                        outcome.timedOut = true
                        beginTermination()
                    case .escalate:
                        ProcessGroup.signal(pid, SIGKILL)
                        arm(.abandon, seconds: 5)
                    case .linger:
                        // Descendants still hold the pipes after the leader exited.
                        outcome.stragglers = ProcessGroup.liveMembers(pid, excluding: pid).count
                        beginTermination()
                    case .abandon:
                        // Something survived SIGKILL (uninterruptible I/O); stop waiting for its output.
                        abandoned = true
                    case nil:
                        break
                    }
                case EVFILT_USER:
                    outcome.cancelled = true
                    beginTermination()
                default:
                    break
                }
            }
        }
        for fd in openReads { close(fd) }
        closeStdin()
        outcome.stragglers += ProcessGroup.terminate(pid, excluding: pid, grace: options.killGrace)
        reapLeader(abandoned: abandoned, status: &outcome.waitStatus)
        lock.withLock {
            closed = true
            close(kq)
        }
        outcome.stdout = outputs[stdoutFD] ?? outcome.stdout
        outcome.stderr = outputs[stderrFD] ?? outcome.stderr
        return outcome
    }

    private func reapLeader(abandoned: Bool, status: inout Int32) {
        guard abandoned else {
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            return
        }
        if waitpid(pid, &status, WNOHANG) == pid { return }
        // Still stuck after SIGKILL: report it killed and reap it whenever the kernel lets go.
        status = SIGKILL
        let pid = self.pid
        Thread.detachNewThread { var ignored: Int32 = 0; _ = waitpid(pid, &ignored, 0) }
    }

    /// Reads everything available; true at end of file.
    private func drain(_ fd: Int32) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                buffer.withUnsafeBytes { outputs[fd]?.append(UnsafeRawBufferPointer(rebasing: $0.prefix(count))) }
                continue
            }
            if count == 0 { return true }
            if errno == EINTR { continue }
            return errno != EAGAIN
        }
    }

    private func feedStdin() {
        guard let fd = stdinFD else { return }
        while inputOffset < input.count {
            let written = input.withUnsafeBytes { bytes in
                write(fd, bytes.baseAddress! + inputOffset, bytes.count - inputOffset)
            }
            if written > 0 { inputOffset += written; continue }
            if written < 0 && errno == EINTR { continue }
            if written < 0 && errno == EAGAIN { return }
            break  // EPIPE: the child stopped reading.
        }
        closeStdin()
    }

    private func closeStdin() {
        guard let fd = stdinFD else { return }
        close(fd)
        stdinFD = nil
    }

    private func arm(_ timer: Timer, seconds: Double) {
        let milliseconds = max(1, Int((seconds * 1000).rounded(.up)))
        change(timer.rawValue, EVFILT_TIMER, EV_ADD | EV_ONESHOT, data: milliseconds)
    }

    @discardableResult
    private func change(_ ident: UInt, _ filter: Int32, _ flags: Int32, fflags: UInt32 = 0, data: Int = 0) -> Bool {
        var event = kevent(ident: ident, filter: Int16(filter), flags: UInt16(flags), fflags: fflags, data: data, udata: nil)
        return kevent(kq, &event, 1, nil, 0, nil) == 0
    }
}
