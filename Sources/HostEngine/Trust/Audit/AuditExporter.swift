import Darwin
import Foundation
import HostKit

/// Feeds new audit records to the administrator's export command (a SIEM forwarder) as JSON lines on stdin.
/// A cursor file remembers the last record delivered, so a failed or interrupted batch is sent again.
final class AuditExporter: @unchecked Sendable {
    let command: [String]
    let cursorURL: URL
    private let queue = DispatchQueue(label: "com.thirdhand.host.audit-export")
    // Only touched on `queue`.
    private var pending: [(seq: Int, line: Data)]
    private var retryAfter = Date.distantPast
    private let log = HostLog.logger("engine")

    /// Records held while the command keeps failing; beyond this the oldest are dropped (they stay in the log).
    static let backlogLimit = 10_000
    static let commandTimeout: TimeInterval = 30
    static let retryDelay: TimeInterval = 30

    init(command: [String], cursorURL: URL, backlog: [(Int, Data)]) {
        self.command = command
        self.cursorURL = cursorURL
        self.pending = backlog.map { (seq: $0.0, line: $0.1) }
        if !pending.isEmpty { queue.async { self.send(force: false) } }
    }

    static func readCursor(_ url: URL) -> Int {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return -1 }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    func enqueue(seq: Int, line: Data) {
        queue.async {
            self.pending.append((seq, line))
            if self.pending.count > Self.backlogLimit {
                self.pending.removeFirst(self.pending.count - Self.backlogLimit)
                self.log.error("Audit export is behind; the oldest unsent records were dropped from the queue")
            }
            self.send(force: false)
        }
    }

    /// Send what is pending now, ignoring the retry delay, and return when done.
    func flush() {
        queue.sync { send(force: true) }
    }

    private func send(force: Bool) {
        guard !pending.isEmpty, force || Date() >= retryAfter else { return }
        let batch = pending
        var input = Data()
        for item in batch {
            input.append(item.line)
            input.append(0x0A)
        }
        if run(input) {
            pending.removeFirst(batch.count)
            try? String(batch.last!.seq).write(to: cursorURL, atomically: true, encoding: .utf8)
            retryAfter = .distantPast
        } else {
            retryAfter = Date().addingTimeInterval(Self.retryDelay)
        }
    }

    /// Run the command with `input` on stdin; true when it exits 0 in time.
    private func run(_ input: Data) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        // A command that exits without reading must not kill the host with SIGPIPE.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try process.run() } catch {
            log.error("Audit export command could not start: \(String(describing: error), privacy: .public)")
            return false
        }
        let writer = stdin.fileHandleForWriting
        DispatchQueue.global(qos: .utility).async {
            try? writer.write(contentsOf: input)
            try? writer.close()
        }
        if exited.wait(timeout: .now() + Self.commandTimeout) == .timedOut {
            process.terminate()
            log.error("Audit export command timed out")
            return false
        }
        if process.terminationStatus != 0 {
            log.error("Audit export command exited with \(process.terminationStatus)")
            return false
        }
        return true
    }
}
