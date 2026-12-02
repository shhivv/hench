import Foundation

/// A thread running its own CFRunLoop, for accessibility observers: their callbacks arrive on the run loop
/// the observer's source is added to, and the host's main run loop belongs to the app.
final class RunLoopThread: @unchecked Sendable {
    private let lock = NSCondition()
    private var runLoop: CFRunLoop?
    private var stopped = false
    private var thread: Thread?

    init(name: String) {
        // The thread keeps this object alive until its run loop ends.
        let thread = Thread { self.main() }
        thread.name = name
        thread.qualityOfService = .userInitiated
        self.thread = thread
        thread.start()
        lock.lock()
        while runLoop == nil { lock.wait() }
        lock.unlock()
    }

    private func main() {
        let loop = CFRunLoopGetCurrent()!
        // A run loop with no source returns at once; this timer keeps it waiting for observer sources.
        let keepAlive = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 1e9, 1e9, 0, 0) { _ in }
        CFRunLoopAddTimer(loop, keepAlive, .defaultMode)
        lock.lock()
        runLoop = loop
        lock.broadcast()
        lock.unlock()
        while !isStopped {
            CFRunLoopRunInMode(.defaultMode, 1.0, false)
        }
        CFRunLoopTimerInvalidate(keepAlive)
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    var loop: CFRunLoop { lock.withLock { runLoop! } }

    /// Run a block on the thread.
    func perform(_ block: @escaping () -> Void) {
        let loop = self.loop
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(loop)
    }

    /// Run a block on the thread and wait for it, up to `timeout` seconds; false when it did not finish in time.
    @discardableResult
    func performAndWait(timeout: Double, _ block: @escaping () -> Void) -> Bool {
        if Thread.current == thread { block(); return true }
        let done = DispatchSemaphore(value: 0)
        perform {
            block()
            done.signal()
        }
        return done.wait(timeout: .now() + timeout) == .success
    }

    /// End the run loop; the thread exits within one turn.
    func stop() {
        lock.withLock { stopped = true }
        CFRunLoopStop(loop)
        CFRunLoopWakeUp(loop)
    }
}
