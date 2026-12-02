import Darwin
import Foundation
import HostKit

let dataLog = HostLog.logger("data")

extension Duration {
    /// The duration in seconds.
    var seconds: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    /// The duration in whole milliseconds, at least 1, for kernel timers.
    var wholeMilliseconds: Int { max(1, Int((seconds * 1000).rounded(.up))) }
}

/// Resumes a continuation exactly once, whichever of several racing callbacks gets there first.
final class ResumeOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) { self.continuation = continuation }

    func resume(_ value: T) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

/// Runs blocking work on a dedicated thread, so long waits (a child process, a pty) never tie up
/// the cooperative pool or a GCD worker.
func onDedicatedThread<T>(_ name: String, _ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        let thread = Thread { continuation.resume(returning: work()) }
        thread.name = name
        thread.start()
    }
}

enum POSIXFailure {
    /// A failed system call as a HostError, with errno in the details.
    static func error(_ code: Int32, _ what: String, _ hostCode: HostError.Code = .commandFailed) -> HostError {
        HostError(hostCode, "\(what): \(String(cString: strerror(code)))", details: ["errno": .number(Double(code))])
    }
}

/// ISO 8601 timestamps with milliseconds, as results report them.
enum ISOTime {
    static func string(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func date(_ text: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
        if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
        // A bare date (an all-day event, a due date) is read as local midnight.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: text)
    }
}

/// Small file-descriptor helpers shared by the shell and the pty.
enum FD {
    static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    }

    /// Keep the descriptor out of every other child the host spawns, so a stray copy never holds a pipe open.
    static func setCloseOnExec(_ fd: Int32) { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

    /// Writing to a pipe whose reader has gone must fail with EPIPE, not kill the host with SIGPIPE.
    static func setNoSigPipe(_ fd: Int32) { _ = fcntl(fd, F_SETNOSIGPIPE, 1) }

    /// A pipe whose ends are close-on-exec: (read, write).
    static func pipe() throws -> (Int32, Int32) {
        var fds: [Int32] = [0, 0]
        guard Darwin.pipe(&fds) == 0 else { throw POSIXFailure.error(errno, "Could not create a pipe") }
        setCloseOnExec(fds[0])
        setCloseOnExec(fds[1])
        return (fds[0], fds[1])
    }
}
