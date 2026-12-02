import Foundation

/// Bounded polling for state that announces itself to no one: the window server's view of a window, a new
/// display's bounds, an app's hidden flag. Only used where no notification exists.
enum Poll {
    /// Checks `condition` every `interval` seconds until it holds or `timeout` passes, then checks once more.
    /// On the main thread the run loop runs in between, since display and workspace updates reach a process
    /// through it (arc-cua's `wait_until`).
    @discardableResult
    static func until(timeout: Double, interval: Double = 0.05, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            pause(interval)
        }
        return condition()
    }

    static func pause(_ seconds: Double) {
        if Thread.isMainThread {
            _ = CFRunLoopRunInMode(.defaultMode, seconds, false)
        } else {
            usleep(useconds_t(max(0, seconds) * 1_000_000))
        }
    }
}
