import Foundation
import HostKit

/// Runs async work for a synchronous caller and waits for it, at most `timeout` seconds.
public enum SyncBridge {
    /// The work's result; `timeout` (and the work cancelled) when it takes longer.
    public static func wait<T>(timeout: Double, _ work: @escaping @Sendable () async throws -> T) throws -> T {
        let box = ResultBox<T>()
        let task = Task.detached { box.set(await Result(awaiting: work)) }
        let deadline = Date().addingTimeInterval(timeout)
        // On the main thread the run loop keeps running, so work that needs it (or the main queue) can finish.
        while Date() < deadline {
            if let result = box.take(waitingUpTo: Thread.isMainThread ? 0 : deadline.timeIntervalSinceNow) {
                return try result.get()
            }
            if Thread.isMainThread { _ = CFRunLoopRunInMode(.defaultMode, 0.005, true) }
        }
        if let result = box.take(waitingUpTo: 0) { return try result.get() }
        task.cancel()
        throw HostError(.timeout, "Gave up after \(Int(timeout * 1000)) ms")
    }
}

private final class ResultBox<T>: @unchecked Sendable {
    private let lock = NSCondition()
    private var result: Result<T, Error>?

    func set(_ result: Result<T, Error>) {
        lock.lock()
        self.result = result
        lock.broadcast()
        lock.unlock()
    }

    func take(waitingUpTo seconds: Double) -> Result<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        if result == nil, seconds > 0 { _ = lock.wait(until: Date().addingTimeInterval(seconds)) }
        return result
    }
}

extension Result where Failure == Error {
    init(awaiting body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
