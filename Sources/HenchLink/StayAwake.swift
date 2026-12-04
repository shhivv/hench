import Foundation
import IOKit.ps
import MacData

/// Keeps the computer from falling asleep when idle, so Hench can answer a text with nobody at it (locked is fine):
/// plugged in, always, unless the person turns that off; on battery, only while Hench is working on something. It takes
/// a "prevent idle system sleep" power assertion and nothing stronger: closing the lid, choosing Sleep, or the battery
/// running low still sleep the computer, and the display still turns off and locks as usual.
public final class StayAwake: @unchecked Sendable {
    /// Whether the computer runs on mains power, and when that changes.
    public struct Power: Sendable {
        public var pluggedIn: @Sendable () -> Bool
        public var changes: @Sendable () -> AsyncStream<Void>

        public init(pluggedIn: @escaping @Sendable () -> Bool, changes: @escaping @Sendable () -> AsyncStream<Void>) {
            self.pluggedIn = pluggedIn; self.changes = changes
        }

        /// This computer's: AC (or a UPS) counts as plugged in.
        public static let system = Power(pluggedIn: { SystemState.power().source != "battery" },
                                         changes: { PowerSourceChanges.shared.stream() })
    }

    /// A held assertion: released once, by `release()`.
    public protocol Hold: AnyObject, Sendable { func release() }

    /// The setting: stay awake while plugged in (on unless turned off).
    public static let whilePluggedInKey = "StayAwakeWhilePluggedIn"
    static let reason = "Hench is ready for your texts"

    private let power: Power
    private let take: @Sendable (String) -> Hold?
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var hold: Hold?
    private var working = false
    private var watch: Task<Void, Never>?

    /// `take` takes the assertion (tests count them instead).
    public init(power: Power = .system, defaults: UserDefaults = .standard,
                take: @escaping @Sendable (String) -> Hold? = { reason in try? PowerAssertion(reason: reason) }) {
        self.power = power
        self.take = take
        self.defaults = defaults
    }

    deinit { hold?.release() }

    /// Whether the person wants the computer kept awake while it's plugged in.
    public var whilePluggedIn: Bool { defaults.object(forKey: Self.whilePluggedInKey) as? Bool ?? true }

    /// Whether the assertion is held now.
    public var isHeld: Bool { lock.withLock { hold != nil } }

    /// Starts following the power source.
    public func start() {
        let changes = power.changes()
        lock.withLock {
            watch?.cancel()
            watch = Task { [weak self] in
                for await _ in changes { self?.update() }
            }
        }
        update()
    }

    /// Stops, letting the computer sleep.
    public func stop() {
        let held = lock.withLock { () -> Hold? in
            watch?.cancel()
            watch = nil
            defer { hold = nil }
            return hold
        }
        held?.release()
    }

    /// Turns "Stay awake while plugged in" on or off.
    public func setWhilePluggedIn(_ on: Bool) {
        defaults.set(on, forKey: Self.whilePluggedInKey)
        update()
    }

    /// Hench started or finished working on something: on battery, it stays awake only meanwhile.
    public func setWorking(_ on: Bool) {
        lock.withLock { working = on }
        update()
    }

    /// Takes or releases the assertion to match the power source, the setting, and whether Hench is working.
    func update() {
        let released = lock.withLock { () -> Hold? in
            let wanted = working || (whilePluggedIn && power.pluggedIn())
            if wanted, hold == nil {
                hold = take(Self.reason)
            } else if !wanted, let held = hold {
                hold = nil
                return held
            }
            return nil
        }
        released?.release()
    }
}

extension PowerAssertion: StayAwake.Hold {}

/// Tells watchers when the computer switches between mains power and battery (IOKit's power source notification, on
/// the main run loop).
final class PowerSourceChanges: @unchecked Sendable {
    static let shared = PowerSourceChanges()

    private let lock = NSLock()
    private var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var source: CFRunLoopSource?

    func stream() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let id = UUID()
        let first = lock.withLock { () -> Bool in
            watchers[id] = continuation
            return source == nil
        }
        continuation.onTermination = { [weak self] _ in self?.lock.withLock { _ = self?.watchers.removeValue(forKey: id) } }
        if first { DispatchQueue.main.async { self.listen() } }
        return stream
    }

    private func listen() {
        guard lock.withLock({ source == nil }) else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let created = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<PowerSourceChanges>.fromOpaque(context).takeUnretainedValue().changed()
        }, context)?.takeRetainedValue() else { return }
        lock.withLock { source = created }
        CFRunLoopAddSource(CFRunLoopGetMain(), created, .defaultMode)
    }

    private func changed() {
        for watcher in lock.withLock({ Array(watchers.values) }) { watcher.yield() }
    }
}
