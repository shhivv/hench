import Foundation
import HostKit

/// Every task one server knows, whichever protocol revision created it and whichever connection asks.
/// The host's `run_task`, `get_task`, `respond_task` and `cancel_task` tools sit on the same store, so a task
/// a planner started through a tool can also be polled with `tasks/get`, and the other way round.
///
/// Tasks live in memory: they end with the process. Expired tasks are dropped (and their work cancelled)
/// whenever the store is next used.
public actor TaskStore {
    /// Lifetimes and polling hints.
    public struct Options: Sendable {
        /// TTL when the client asks for none; nil keeps tasks until the process ends.
        public var defaultTTLMs: Int?
        /// The longest TTL granted; longer requests are cut to it.
        public var maxTTLMs: Int?
        /// The polling interval suggested to clients.
        public var pollIntervalMs: Int?
        /// How many expired ids to remember, to tell "expired" from "never existed".
        public var rememberExpired: Int

        public init(defaultTTLMs: Int? = 3_600_000, maxTTLMs: Int? = 86_400_000, pollIntervalMs: Int? = 1_000, rememberExpired: Int = 256) {
            self.defaultTTLMs = defaultTTLMs
            self.maxTTLMs = maxTTLMs
            self.pollIntervalMs = pollIntervalMs
            self.rememberExpired = rememberExpired
        }
    }

    private struct Record {
        var task: MCPTask
        var handle: TaskHandle?
        var onCancel: (@Sendable () -> Void)?
        var terminalWaiters: [UUID: CheckedContinuation<MCPTask, Error>] = [:]
        var inputWaiter: CheckedContinuation<[String: JSONValue], Error>?
        var answers: [String: JSONValue] = [:]
        var usedInputKeys: Set<String> = []
    }

    /// Lifetimes and polling hints for new tasks.
    public nonisolated let options: Options
    private let now: @Sendable () -> Date
    private var records: [String: Record] = [:]
    private var expired: [String] = []
    private var listeners: [UUID: AsyncStream<MCPTask>.Continuation] = [:]

    /// `now` is injectable so tests can expire tasks without waiting.
    public init(options: Options = Options(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.options = options
        self.now = now
    }

    // MARK: Creating

    /// Creates a task in `working` for work the caller runs itself; end it with `complete` or `fail`.
    public func create(owner: String? = nil, ttlMs: Int? = nil, statusMessage: String? = nil, metadata: JSONValue? = nil) -> MCPTask {
        purgeExpired()
        let created = now()
        let task = MCPTask(
            id: UUID().uuidString.lowercased(), status: .working, statusMessage: statusMessage, createdAt: created,
            lastUpdatedAt: created, ttlMs: grantedTTL(ttlMs), pollIntervalMs: options.pollIntervalMs, owner: owner,
            inputRequests: [:], outcome: nil, metadata: metadata)
        records[task.id] = Record(task: task)
        return task
    }

    /// Creates a task and runs `work` for it in the background. Its outcome ends the task unless the task was
    /// cancelled first. The task can be read before this returns, as both task specifications require.
    public func start(owner: String? = nil, ttlMs: Int? = nil, statusMessage: String? = nil, metadata: JSONValue? = nil,
                      work: @escaping @Sendable (TaskHandle) async -> MCPTask.Outcome) -> MCPTask {
        let task = create(owner: owner, ttlMs: ttlMs, statusMessage: statusMessage, metadata: metadata)
        let handle = TaskHandle(id: task.id, store: self)
        let runner = Task.detached { [self] in
            let outcome = await work(handle)
            await self.finish(task.id, outcome)
        }
        records[task.id]?.handle = handle
        records[task.id]?.onCancel = { runner.cancel() }
        return task
    }

    /// Runs `hook` when the task is cancelled or expires, for work started outside `start`.
    public func onCancel(_ id: String, _ hook: @escaping @Sendable () -> Void) {
        records[id]?.onCancel = hook
    }

    // MARK: Reading

    /// One task; throws `TaskLookupError` when it is unknown or expired.
    public func task(_ id: String) throws -> MCPTask {
        purgeExpired()
        guard let record = records[id] else { throw lookupError(id) }
        return record.task
    }

    /// Tasks, oldest first; only `owner`'s when given.
    public func tasks(owner: String? = nil) -> [MCPTask] {
        purgeExpired()
        return records.values.map(\.task).filter { owner == nil || $0.owner == owner }.sorted { $0.createdAt < $1.createdAt }
    }

    /// Waits until the task is terminal and returns it. Throws when the task expires first or the waiter is cancelled.
    public func waitUntilTerminal(_ id: String) async throws -> MCPTask {
        let current = try task(id)
        if current.status.isTerminal { return current }
        let token = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MCPTask, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                guard records[id] != nil else { continuation.resume(throwing: lookupError(id)); return }
                if let task = records[id]?.task, task.status.isTerminal { continuation.resume(returning: task); return }
                records[id]?.terminalWaiters[token] = continuation
            }
        } onCancel: {
            Task { await self.dropWaiter(id, token) }
        }
    }

    /// A stream of every task change, for status notifications. Ends when the consumer stops.
    public func updates() -> AsyncStream<MCPTask> {
        let (stream, continuation) = AsyncStream<MCPTask>.makeStream()
        let token = UUID()
        listeners[token] = continuation
        continuation.onTermination = { _ in Task { await self.removeListener(token) } }
        return stream
    }

    // MARK: Changing

    /// Describes what the work is doing now.
    public func setStatusMessage(_ id: String, _ message: String?) {
        update(id) { $0.statusMessage = message }
    }

    /// Replaces the host's own detail on the task.
    public func setMetadata(_ id: String, _ metadata: JSONValue?) {
        update(id) { $0.metadata = metadata }
    }

    /// Ends the task with the result its request would have returned (for a tool call, even one with `isError`).
    public func complete(_ id: String, result: JSONValue) { finish(id, .result(result)) }

    /// Ends the task with the JSON-RPC error its request would have raised.
    public func fail(_ id: String, error: JSONRPCError) { finish(id, .error(error)) }

    /// Cancels the task and its work. A terminal task is returned unchanged.
    @discardableResult
    public func cancel(_ id: String, message: String? = nil) throws -> MCPTask {
        purgeExpired()
        guard var record = records[id] else { throw lookupError(id) }
        guard !record.task.status.isTerminal else { return record.task }
        record.task.status = .cancelled
        record.task.statusMessage = message ?? "The task was cancelled by request."
        record.task.inputRequests = [:]
        record.task.lastUpdatedAt = now()
        stopWork(&record)
        records[id] = record
        settle(id)
        publish(record.task)
        return record.task
    }

    // MARK: Input

    /// Moves the task to `input_required` with these requests and waits until every one is answered.
    public func requestInput(_ id: String, _ requests: [String: JSONValue]) async throws -> [String: JSONValue] {
        purgeExpired()
        guard var record = records[id] else { throw lookupError(id) }
        guard !record.task.status.isTerminal else { throw CancellationError() }
        guard record.inputWaiter == nil, record.task.inputRequests.isEmpty else {
            throw HostError.invalidArguments("Task \(id) is already waiting for input")
        }
        guard !requests.isEmpty else { return [:] }
        // Keys are unique for the task's lifetime, so a late answer can never be mistaken for a newer request's.
        if let reused = requests.keys.sorted().first(where: record.usedInputKeys.contains) {
            throw HostError.invalidArguments("Input key \(reused) was already used in task \(id)")
        }
        record.usedInputKeys.formUnion(requests.keys)
        record.task.inputRequests = requests
        record.answers = [:]
        record.task.status = .inputRequired
        record.task.lastUpdatedAt = now()
        records[id] = record
        publish(record.task)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: JSONValue], Error>) in
                guard !Task.isCancelled, records[id]?.task.status == .inputRequired else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                records[id]?.inputWaiter = continuation
                deliverAnswers(id)
            }
        } onCancel: {
            Task { await self.abandonInput(id) }
        }
    }

    /// Answers outstanding input requests. Keys that are not outstanding are ignored; a partial set leaves the
    /// task in `input_required` until the rest arrive.
    public func provideInput(_ id: String, _ responses: [String: JSONValue]) throws {
        purgeExpired()
        guard var record = records[id] else { throw lookupError(id) }
        let accepted = responses.filter { record.task.inputRequests[$0.key] != nil }
        guard !accepted.isEmpty, record.task.status == .inputRequired else { return }
        for (key, value) in accepted {
            record.answers[key] = value
            record.task.inputRequests[key] = nil
        }
        record.task.lastUpdatedAt = now()
        records[id] = record
        if !deliverAnswers(id) { publish(record.task) }
    }

    // MARK: Expiry

    /// Drops tasks whose TTL has passed, cancelling any that are still running.
    public func purgeExpired() {
        let current = now()
        for (id, record) in records {
            guard let expiry = record.task.expiresAt, expiry <= current else { continue }
            var record = record
            records[id] = nil
            if !record.task.status.isTerminal { stopWork(&record) }
            for waiter in record.terminalWaiters.values { waiter.resume(throwing: TaskLookupError.expired(id)) }
            expired.append(id)
        }
        if expired.count > options.rememberExpired { expired.removeFirst(expired.count - options.rememberExpired) }
    }

    // MARK: Private

    private func grantedTTL(_ requested: Int?) -> Int? {
        let wanted = requested.flatMap { $0 >= 0 ? $0 : nil } ?? options.defaultTTLMs
        guard let limit = options.maxTTLMs else { return wanted }
        return min(wanted ?? limit, limit)
    }

    private func lookupError(_ id: String) -> TaskLookupError {
        expired.contains(id) ? .expired(id) : .notFound(id)
    }

    private func update(_ id: String, _ change: (inout MCPTask) -> Void) {
        purgeExpired()
        guard var record = records[id] else { return }
        change(&record.task)
        record.task.lastUpdatedAt = now()
        records[id] = record
        publish(record.task)
    }

    private func finish(_ id: String, _ outcome: MCPTask.Outcome) {
        purgeExpired()
        guard var record = records[id], !record.task.status.isTerminal else { return }
        record.task.outcome = outcome
        record.task.inputRequests = [:]
        record.task.lastUpdatedAt = now()
        switch outcome {
        case .result:
            record.task.status = .completed
        case .error(let error):
            record.task.status = .failed
            record.task.statusMessage = error.message
        }
        record.inputWaiter?.resume(throwing: CancellationError())
        record.inputWaiter = nil
        records[id] = record
        settle(id)
        publish(record.task)
    }

    /// Stops the work behind a task that will not finish normally.
    private func stopWork(_ record: inout Record) {
        record.handle?.flag.set()
        record.onCancel?()
        record.inputWaiter?.resume(throwing: CancellationError())
        record.inputWaiter = nil
    }

    /// Wakes everyone waiting for a terminal task.
    private func settle(_ id: String) {
        guard let record = records[id], record.task.status.isTerminal else { return }
        for waiter in record.terminalWaiters.values { waiter.resume(returning: record.task) }
        records[id]?.terminalWaiters = [:]
    }

    /// Hands the answers to the waiting work once all are in; false while some are still outstanding.
    @discardableResult
    private func deliverAnswers(_ id: String) -> Bool {
        guard var record = records[id], record.task.status == .inputRequired, record.task.inputRequests.isEmpty,
              let waiter = record.inputWaiter else { return false }
        let answers = record.answers
        record.answers = [:]
        record.inputWaiter = nil
        record.task.status = .working
        record.task.lastUpdatedAt = now()
        records[id] = record
        publish(record.task)
        waiter.resume(returning: answers)
        return true
    }

    private func abandonInput(_ id: String) {
        records[id]?.inputWaiter?.resume(throwing: CancellationError())
        records[id]?.inputWaiter = nil
    }

    private func dropWaiter(_ id: String, _ token: UUID) {
        records[id]?.terminalWaiters.removeValue(forKey: token)?.resume(throwing: CancellationError())
    }

    private func removeListener(_ token: UUID) { listeners[token] = nil }

    private func publish(_ task: MCPTask) {
        for listener in listeners.values { listener.yield(task) }
    }
}
