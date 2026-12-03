import Foundation

/// Whether the person's screen is locked, and word when that changes. While it is locked, macOS hides every app's
/// windows from accessibility, refuses screenshots and drops input, so work that needs the screen can't be done; work
/// through data, files and apps' scripting goes on. The live source is MacSystem's `SystemScreenLock`; tests pass
/// their own.
public protocol ScreenLockSource: Sendable {
    /// Whether the screen is locked now.
    var isLocked: Bool { get }
    /// Every change from now on, until the stream is dropped: true when the screen locks, false when it unlocks.
    func changes() -> AsyncStream<Bool>
}

extension HostError {
    /// An operation that needs the screen (windows, pixels or input), refused at once because it is locked.
    public static func screenLocked(_ op: String) -> HostError {
        HostError(.screenLocked,
                  "The screen is locked, so \(op) can't work until it's unlocked: macOS hides windows and refuses screenshots and input while it's locked. Tools that don't need the screen (files, email, calendars, reminders, contacts, browser tabs, apps' scripting) still work.",
                  details: ["screen_locked": true])
    }
}
