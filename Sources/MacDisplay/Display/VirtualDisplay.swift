import CoreGraphics
import Foundation
import HostKit
import MacSystem

/// An invisible display, the mechanism behind Screen Sharing's headless sessions: windows moved onto it are on
/// screen as far as the window server and their app are concerned, so they render, expose accessibility and
/// take input, while the user never sees them. Private API (`CGVirtualDisplay`), created on first use and
/// removed when the last user releases it.
///
/// The window server removes a display only while displays are awake: one released while the user's screens
/// sleep stays listed until they wake, before anyone could move the pointer onto it.
public final class VirtualDisplay: @unchecked Sendable {
    /// The display every part of the host shares.
    public static let shared = VirtualDisplay()

    /// Vendor and product id of the host's displays ("tH", as arc-cua's).
    public static let vendorID: UInt32 = 0x7448

    /// One display as it is now.
    public struct Info: Hashable, Sendable {
        public let id: CGDirectDisplayID
        /// Global bounds, in points.
        public let bounds: Rect
        public let serial: UInt32
    }

    /// Serials tried in turn: a display released while screens sleep keeps its serial until they wake, and a
    /// small set keeps the window server's saved arrangements from piling up.
    static let serials: [UInt32] = [1, 2, 3, 4]

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.thirdhand.host.virtual-display")
    private var display: (object: AnyObject, info: Info)?
    private var references = 0

    public init() {}

    // MARK: Availability

    /// Whether this macOS has the virtual display classes and private APIs are allowed.
    public static var isAvailable: Bool { (try? requireAvailable()) != nil }

    /// Throws `private_api_unavailable`, naming what is missing, when a virtual display cannot be made here.
    public static func requireAvailable() throws {
        guard PrivateAPI.enabled else {
            throw HostError(.privateAPIUnavailable, "Parking windows needs a private macOS API, and private APIs are turned off",
                            details: ["symbol": "CGVirtualDisplay"])
        }
        if !VirtualDisplayFactory.missingClasses.isEmpty { throw unavailableError() }
    }

    static func unavailableError() -> HostError {
        let missing = VirtualDisplayFactory.missingClasses.joined(separator: ", ")
        return HostError(.privateAPIUnavailable, "Parking windows needs \(missing), which this macOS (\(MacOS.versionString)) does not have",
                         details: ["symbol": .string(missing)])
    }

    // MARK: Using

    /// The display, created when nobody holds it yet. Every `acquire` needs one `release`.
    public func acquire() throws -> Info {
        try lock.withLock {
            if let display, CGDisplayIsOnline(display.info.id) != 0 {
                references += 1
                return current(display.info)
            }
            if display != nil { log.error("The virtual display went away while in use; making a new one") }
            let made = try make()
            display = made
            references = 1
            return made.info
        }
    }

    /// Gives back one `acquire`; the display is removed when none is left.
    public func release() {
        let removed: CGDirectDisplayID? = lock.withLock {
            guard references > 0 else { return nil }
            references -= 1
            guard references == 0, let display else { return nil }
            self.display = nil
            return display.info.id
        }
        if let removed {
            ShareableContent.shared.invalidate()
            log.info("Released virtual display \(removed)")
        }
    }

    /// The display while someone holds it.
    public var current: Info? {
        lock.withLock { display.map { current($0.info) } }
    }

    /// How many holders the display has.
    public var holders: Int { lock.withLock { references } }

    /// Whether a global point is on the host's display.
    public func contains(_ point: Point) -> Bool {
        current?.bounds.contains(point) ?? false
    }

    /// Displays of the host's (by vendor and product id) the window server still lists, including any waiting
    /// for the screens to wake to be removed.
    public static func listedDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter(isHosts)
    }

    static func isHosts(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(id) == vendorID && CGDisplayModelNumber(id) == vendorID && CGDisplayIsBuiltin(id) == 0
    }

    // MARK: Making

    private func current(_ info: Info) -> Info {
        let bounds = CGDisplayBounds(info.id)
        return bounds.isEmpty ? info : Info(id: info.id, bounds: Rect(bounds), serial: info.serial)
    }

    private func make() throws -> (object: AnyObject, info: Info) {
        try Self.requireAvailable()
        let started = HostClock.nowMs()
        let before = Self.userDisplays()
        let taken = Set(Self.listedDisplays().map { CGDisplaySerialNumber($0) })
        for serial in Self.serials where !taken.contains(serial) {
            guard let (object, id) = try VirtualDisplayFactory.make(name: "Third Hand", serial: serial, width: 1920, height: 1080, queue: queue) else {
                continue
            }
            // The new display's bounds reach this process a moment after it exists.
            guard Poll.until(timeout: 3, { !CGDisplayBounds(id).isEmpty }) else {
                throw HostError(.targetUnavailable, "The virtual display did not become ready")
            }
            var bounds = Rect(CGDisplayBounds(id))
            let plan = DisplayPlacement.plan(virtual: bounds, before: before, after: Self.userDisplays())
            let mirrored = CGDisplayIsInMirrorSet(id) != 0
            if plan != nil || mirrored {
                let result = DisplayPlacement.apply(plan, virtualID: id, unmirror: mirrored)
                if result != .success { log.error("Could not place the virtual display clear of the user's displays: CGError \(result.rawValue)") }
                Poll.until(timeout: 1) { plan.map { abs(CGDisplayBounds(id).origin.x - $0.virtualOrigin.x) < 1 } ?? true }
                bounds = Rect(CGDisplayBounds(id))
            }
            ShareableContent.shared.invalidate()
            log.info("Virtual display \(id) serial \(serial) at \(bounds.x),\(bounds.y) in \(HostClock.elapsedMs(since: started)) ms")
            return (object, Info(id: id, bounds: bounds, serial: serial))
        }
        throw HostError(.targetUnavailable, "The window server refused a new virtual display; earlier ones may still be waiting for the screens to wake to be removed")
    }

    /// The user's displays (every display but the host's) and their bounds, asleep ones included.
    static func userDisplays() -> [CGDirectDisplayID: Rect] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [:] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [:] }
        var displays: [CGDirectDisplayID: Rect] = [:]
        for id in ids.prefix(Int(count)) where !isHosts(id) { displays[id] = Rect(CGDisplayBounds(id)) }
        return displays
    }
}
