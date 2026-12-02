import Foundation
import HostKit

/// Runs `operation`, giving up after `seconds` with a `timeout` error. Unlike a task group, it returns at the
/// deadline even when the operation ignores cancellation: a hung undo must not stall the rest of cleanup.
func withDeadline<T: Sendable>(
    _ seconds: TimeInterval, _ label: String, _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let settled = Locked(false)
    let work = Locked<Task<Void, Never>?>(nil)
    let timer = Locked<Task<Void, Never>?>(nil)
    return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
        @Sendable func settle(_ result: Result<T, Error>) {
            let first = settled.withLock { done -> Bool in
                defer { done = true }
                return !done
            }
            guard first else { return }
            work.current?.cancel()
            timer.current?.cancel()
            continuation.resume(with: result)
        }
        work.withLock { $0 = Task { settle(await Result { try await operation() }) } }
        timer.withLock {
            $0 = Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                settle(.failure(HostError(.timeout, "\(label) did not finish within \(seconds) s")))
            }
        }
    }
}

extension Result where Failure == Error {
    init(catching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
