import CoreGraphics
import Foundation
import HostKit

/// The login session's lock, as the window server and loginwindow report it: `CGSSessionScreenIsLocked` for now, and
/// loginwindow's `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` notifications for changes.
public final class SystemScreenLock: ScreenLockSource, @unchecked Sendable {
    public static let shared = SystemScreenLock()

    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Bool>.Continuation] = [:]
    private var observing = false

    public init() {}

    public var isLocked: Bool { Self.sessionLocked() }

    /// The window server sets the key only while the screen is locked.
    public static func sessionLocked() -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true
    }

    public func changes() -> AsyncStream<Bool> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.continuations[id] = nil } }
        let start = lock.withLock { () -> Bool in
            continuations[id] = continuation
            defer { observing = true }
            return !observing
        }
        if start { observe() }
        return stream
    }

    /// Distributed notifications come on the main run loop, which the app runs.
    private func observe() {
        DispatchQueue.main.async { [weak self] in
            let center = DistributedNotificationCenter.default()
            for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
                center.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { _ in self?.tell(locked) }
            }
        }
    }

    private func tell(_ locked: Bool) {
        for continuation in lock.withLock({ Array(continuations.values) }) { continuation.yield(locked) }
    }
}
