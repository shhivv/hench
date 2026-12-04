import Foundation
import MacData

/// Where setting up "Keep working with the lid closed" stands: its helper is a LaunchDaemon the person allows once.
public enum LidSetup: Sendable, Equatable {
    /// Not asked for.
    case off
    /// Asked for; waiting for the person to allow it in System Settings › Login Items.
    case needsApproval
    /// Allowed and running.
    case ready
    /// This copy of the app doesn't carry the helper.
    case missing
}

/// What keeps the computer awake with its lid closed (the app's root helper; tests use a fake).
public protocol LidKeeper: Sendable {
    var setup: LidSetup { get }
    /// Keeps the computer awake, lid closed or not: nil, or why it couldn't.
    func hold() async -> String?
    /// Still keeping it awake for us: false if the helper restarted or let go.
    func checkIn() async -> Bool
    /// Lets the computer sleep again.
    func release() async
}

/// "Keep working with the lid closed": while it's on and the helper is allowed, the computer doesn't sleep when its lid
/// closes, so Hench keeps answering texts. Plugged in, always; on battery, until it's down to `batteryFloor`; never
/// while the computer is critically hot. The helper also turns sleep back on if this stops checking in (a crash).
/// It doesn't stop the screen turning off or locking: work that needs the screen waits for it to be unlocked.
public final class LidAwake: @unchecked Sendable {
    public static let enabledKey = "KeepWorkingWithLidClosed"
    /// On battery, it lets the computer sleep once the charge is this low.
    public static let batteryFloor = 20
    /// How often it checks in with the helper and looks at the power again.
    static let tick: Duration = .seconds(45)

    /// What decides it, read fresh each time.
    public struct Conditions: Sendable, Equatable {
        public var pluggedIn: Bool
        public var batteryPercent: Int?
        public var critical: Bool

        public init(pluggedIn: Bool, batteryPercent: Int?, critical: Bool) {
            self.pluggedIn = pluggedIn; self.batteryPercent = batteryPercent; self.critical = critical
        }

        /// This computer's now.
        public static func system() -> Conditions {
            let power = SystemState.power()
            return Conditions(pluggedIn: power.source != "battery", batteryPercent: power.batteries.first?.percent,
                              critical: ProcessInfo.processInfo.thermalState == .critical)
        }
    }

    /// Where it stands, for Settings.
    public enum State: Sendable, Equatable {
        case off
        case needsApproval
        /// Keeping the computer awake.
        case on
        /// Allowed, but letting it sleep for now (why, in words).
        case paused(String)
        case failed(String)
    }

    private let keeper: LidKeeper
    private let defaults: UserDefaults
    private let conditions: @Sendable () -> Conditions
    private let lock = NSLock()
    private var held = false
    private var current: State = .off
    private var loop: Task<Void, Never>?
    private var nudges: AsyncStream<Void>.Continuation?
    /// Told whenever the state changes (on the caller's side to hop to the main actor).
    public var onChange: (@Sendable (State) -> Void)?

    public init(keeper: LidKeeper, defaults: UserDefaults = .standard,
                conditions: @escaping @Sendable () -> Conditions = { Conditions.system() }) {
        self.keeper = keeper
        self.defaults = defaults
        self.conditions = conditions
    }

    /// Whether the person turned it on.
    public var isEnabled: Bool { defaults.bool(forKey: Self.enabledKey) }
    public var state: State { lock.withLock { current } }

    /// Whether to keep the computer awake, given the setting and the conditions; or why not.
    static func decide(enabled: Bool, setup: LidSetup, _ now: Conditions) -> State {
        guard enabled else { return .off }
        switch setup {
        case .off, .needsApproval: return .needsApproval
        case .missing: return .failed("This copy of Hench doesn't have its helper")
        case .ready: break
        }
        if now.critical { return .paused("Your Mac is too hot") }
        if !now.pluggedIn {
            guard let percent = now.batteryPercent else { return .paused("Can't read the battery") }
            if percent <= batteryFloor { return .paused("The battery is at \(percent)%") }
        }
        return .on
    }

    /// Starts following the setting, the power and the helper.
    public func start() {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let power = PowerSourceChanges.shared.stream()
        lock.withLock {
            loop?.cancel()
            nudges = continuation
            loop = Task { [weak self] in
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { for await _ in power { continuation.yield() } }
                    group.addTask {
                        while !Task.isCancelled {
                            try? await Task.sleep(for: Self.tick)
                            continuation.yield()
                        }
                    }
                    group.addTask { [weak self] in
                        await self?.update()
                        for await _ in stream {
                            guard !Task.isCancelled else { break }
                            await self?.update()
                        }
                    }
                    await group.next()
                    group.cancelAll()
                }
            }
        }
    }

    /// Looks again now (the setting changed, or the helper was just allowed).
    public func nudge() { _ = lock.withLock { nudges?.yield() } }

    /// Turns it on or off. Turning it on is what asks for the helper; `register` does that and says where it stands.
    public func setEnabled(_ on: Bool) {
        defaults.set(on, forKey: Self.enabledKey)
        nudge()
    }

    /// Stops following and lets the computer sleep.
    public func stop() async {
        lock.withLock { loop?.cancel(); loop = nil; nudges = nil }
        if lock.withLock({ held }) { await keeper.release() }
        lock.withLock { held = false }
    }

    /// Holds, checks in or lets go to match the setting and the conditions.
    func update() async {
        var next = Self.decide(enabled: isEnabled, setup: keeper.setup, conditions())
        let wasHeld = lock.withLock { held }
        if next == .on {
            if wasHeld, await keeper.checkIn() {
                // Still holding.
            } else if let why = await keeper.hold() {
                lock.withLock { held = false }
                next = .failed(why)
            } else {
                lock.withLock { held = true }
            }
        } else if wasHeld {
            await keeper.release()
            lock.withLock { held = false }
        }
        let changed = lock.withLock { () -> Bool in
            defer { current = next }
            return current != next
        }
        if changed { onChange?(next) }
    }
}
