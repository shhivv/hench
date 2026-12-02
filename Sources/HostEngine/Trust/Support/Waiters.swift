import Foundation

/// Suspended callers waiting on a key, owned by an actor. Each waiter resumes exactly once: by a value,
/// a timeout or cancellation, whichever comes first.
struct Waiters<Key: Hashable, Value> {
    private var waiting: [Key: [UUID: CheckedContinuation<Value, Error>]] = [:]

    mutating func add(_ key: Key, _ token: UUID, _ continuation: CheckedContinuation<Value, Error>) {
        waiting[key, default: [:]][token] = continuation
    }

    /// Resume one waiter; false when it already resumed.
    @discardableResult
    mutating func resume(_ key: Key, _ token: UUID, with result: Result<Value, Error>) -> Bool {
        guard let continuation = waiting[key]?.removeValue(forKey: token) else { return false }
        if waiting[key]?.isEmpty == true { waiting[key] = nil }
        continuation.resume(with: result)
        return true
    }

    mutating func resumeAll(_ key: Key, with result: Result<Value, Error>) {
        guard let all = waiting.removeValue(forKey: key) else { return }
        for continuation in all.values { continuation.resume(with: result) }
    }

    /// Resume every waiter whose key passes `filter`, each with its own result.
    mutating func resumeAll(where filter: (Key) -> Result<Value, Error>?) {
        for key in Array(waiting.keys) {
            guard let result = filter(key) else { continue }
            resumeAll(key, with: result)
        }
    }

    func count(_ key: Key) -> Int { waiting[key]?.count ?? 0 }
}

/// Sleeps for `seconds`, returning early (without throwing) when cancelled.
func sleepQuietly(_ seconds: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
}
