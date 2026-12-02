import Foundation
import HostKit
import OSAKit

/// Runs blocking OSA and Apple Event work on dedicated threads and returns by the deadline whatever happens.
///
/// Why threads, and why this is safe: NSAppleScript shares one AppleScript component instance across the
/// process and is documented for main-thread use only. AppleScript itself has been thread-safe since
/// Mac OS X 10.6 as long as each thread uses its own component instance, so each run here creates its own
/// `OSALanguageInstance` (OSAKit) on its own thread and never shares it. Sending Apple Events with a reply
/// (AESendMessage) is thread-safe and waits on a per-thread reply port, so no main run loop is involved.
///
/// The one exception found on macOS 27: the first use of scripting additions (`current date`, `path to`,
/// `do shell script`) must happen on the main thread, or every later use from a background thread hangs.
/// `OSAWarmup` runs a trivial script on the main thread once, before the first run.
///
/// Stopping: AppleScript checks the run between statements (the active proc), every event's timeout is cut
/// to the time left (the send proc), and cancellation is checked before each event. What cannot be
/// interrupted (a JXA loop that sends no events, a scripting addition already blocking) is abandoned at the
/// deadline: the caller gets `timeout` or `cancelled`, the thread finishes on its own, and the session
/// refuses any further event from it. Too many abandoned threads still running refuse new runs.
enum ScriptWorker {
    /// Abandoned runs still executing before new runs are refused.
    static let maxStuck = 4
    /// How long past the deadline cooperative stopping gets before the run is abandoned.
    static let grace: TimeInterval = 0.25

    private static let stuck = Counter()

    static var stuckCount: Int { stuck.value }

    static func run<T: Sendable>(_ session: ScriptSession, label: String, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        guard stuck.value < maxStuck else {
            throw HostError(.timeout, "\(stuck.value) earlier scripts are still running past their deadlines; try again when they finish",
                            details: ["stuck": .number(Double(stuck.value))])
        }
        let completion = Completion<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                completion.attach(continuation)
                let thread = Thread {
                    OSAWarmup.ensure()
                    let result = Result { try body() }
                    if !completion.resume(result) {
                        stuck.add(-1)
                        HostLog.logger("scripting").notice("An abandoned \(label, privacy: .public) run finished")
                    }
                }
                thread.name = "com.thirdhand.scripting.\(label)"
                thread.stackSize = 8 << 20
                thread.start()
                DispatchQueue.global().asyncAfter(deadline: session.deadline + grace) {
                    session.stop(.timedOut)
                    let error = HostError(.timeout, "\(label) did not finish within \(ScriptErrors.formatted(session.timeout)) s")
                    if completion.resume(.failure(error)) {
                        stuck.add(1)
                        HostLog.logger("scripting").error("Abandoned a \(label, privacy: .public) run at its deadline")
                    }
                }
            }
        } onCancel: {
            session.stop(.cancelled)
            if completion.resume(.failure(HostError(.cancelled, "Cancelled"))) { stuck.add(1) }
        }
    }
}

/// Resumes a continuation exactly once, from whichever of the worker, the deadline or cancellation comes first.
final class Completion<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var early: Result<T, Error>?
    private var finished = false

    func attach(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let early {
            lock.unlock()
            continuation.resume(with: early)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    /// True when this call delivered the result; false when another already had.
    @discardableResult
    func resume(_ result: Result<T, Error>) -> Bool {
        lock.lock()
        guard !finished else { lock.unlock(); return false }
        finished = true
        guard let continuation else {
            early = result
            lock.unlock()
            return true
        }
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
        return true
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add(_ delta: Int) { lock.withLock { count += delta } }

    /// True for the first caller only.
    func claim() -> Bool {
        lock.withLock {
            guard count == 0 else { return false }
            count = 1
            return true
        }
    }
}

/// Loads the OSA components and scripting additions on the main thread once (see `ScriptWorker`).
public enum OSAWarmup {
    private static let attempted = Counter()

    /// Call once from the main thread at startup to avoid the first run's wait; runs also do it on demand.
    public static func prepare() { ensure() }

    static func ensure() {
        guard attempted.claim() else { return }
        if Thread.isMainThread { warm(); return }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            warm()
            done.signal()
        }
        if done.wait(timeout: .now() + 2) == .timedOut {
            HostLog.logger("scripting").error("The main thread is not serving its queue; scripting additions may hang until their deadline")
        }
    }

    static func warm() {
        for (language, source) in [("AppleScript", "return 1"), ("JavaScript", "1")] {
            guard let osaLanguage = OSALanguage(forName: language) else { continue }
            var error: NSDictionary?
            _ = OSAScript(source: source, language: osaLanguage).executeAndReturnError(&error)
        }
    }
}
