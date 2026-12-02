import CoreGraphics
import Foundation
import HostKit
import MacSystem
import ObjectiveC

/// A process serial number: the window server's handle on a process.
public struct PSN: Hashable, Sendable {
    public var high: UInt32
    public var low: UInt32
    public init(high: UInt32 = 0, low: UInt32 = 0) { self.high = high; self.low = low }
}

/// Runtime bindings to the private WindowServer (SkyLight) calls that address input to one process and
/// window without raising it. Each resolves through `PrivateAPI.require`, so a missing symbol is a
/// `private_api_unavailable` error and never a silent fallback.
public enum SkyLight {
    typealias PostToPid = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Void
    typealias SetIntegerField = @convention(c) (UnsafeMutableRawPointer, UInt32, Int64) -> Void
    typealias SetWindowLocation = @convention(c) (UnsafeMutableRawPointer, CGPoint) -> Void
    typealias PostEventRecord = @convention(c) (UnsafeRawPointer, UnsafePointer<UInt8>) -> Int32
    typealias GetFrontProcess = @convention(c) (UnsafeMutableRawPointer) -> Int32
    typealias ProcessForPID = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32
    typealias ProcessPID = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<pid_t>) -> Int32
    typealias MainConnection = @convention(c) () -> UInt32
    typealias WindowOwner = @convention(c) (UInt32, UInt32, UnsafeMutablePointer<UInt32>) -> Int32
    typealias ConnectionPSN = @convention(c) (UInt32, UnsafeMutableRawPointer) -> Int32
    typealias SetAuthenticationMessage = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Void
    typealias AuthenticationFactory = @convention(c) (AnyClass, Selector, UnsafeMutableRawPointer, Int32, UInt32) -> Unmanaged<AnyObject>?
    typealias SetFrontProcess = @convention(c) (UnsafeRawPointer, UInt32, UInt32) -> Int32

    /// The symbols background input cannot work without (arc-cua's REQUIRED).
    public static let required = [
        "SLEventPostToPid", "SLEventSetIntegerValueField", "CGEventSetWindowLocation",
        "SLPSPostEventRecordTo", "_SLPSGetFrontProcess", "GetProcessForPID",
    ]

    /// Every symbol this module binds, for capability reports.
    public static let all = required + [
        "GetProcessPID", "CGSMainConnectionID", "SLSGetWindowOwner", "SLSGetConnectionPSN",
        "SLEventSetAuthenticationMessage", "_SLPSSetFrontProcessWithOptions",
    ]

    static let feature = "Background input"

    /// Throws `private_api_unavailable` naming the first required symbol this macOS lacks.
    public static func ensureAvailable() throws {
        _ = try PrivateAPI.require("SLEventPostToPid", as: PostToPid.self, for: feature)
        _ = try PrivateAPI.require("SLEventSetIntegerValueField", as: SetIntegerField.self, for: feature)
        _ = try PrivateAPI.require("CGEventSetWindowLocation", as: SetWindowLocation.self, for: feature)
        _ = try PrivateAPI.require("SLPSPostEventRecordTo", as: PostEventRecord.self, for: feature)
        _ = try PrivateAPI.require("_SLPSGetFrontProcess", as: GetFrontProcess.self, for: feature)
        _ = try PrivateAPI.require("GetProcessForPID", as: ProcessForPID.self, for: feature)
    }

    /// Whether every required symbol resolves (and private APIs are on).
    public static var isAvailable: Bool { (try? ensureAvailable()) != nil }

    static func pointer(_ event: CGEvent) -> UnsafeMutableRawPointer {
        Unmanaged.passUnretained(event).toOpaque()
    }

    // MARK: Events

    /// Posts an event to one process through the window server (`SLEventPostToPid`).
    public static func post(_ event: CGEvent, to pid: pid_t) throws {
        let post = try PrivateAPI.require("SLEventPostToPid", as: PostToPid.self, for: feature)
        post(pid, pointer(event))
    }

    /// Sets an integer field, including the window-server fields CGEventField does not name.
    public static func setField(_ event: CGEvent, _ field: UInt32, _ value: Int64) throws {
        let set = try PrivateAPI.require("SLEventSetIntegerValueField", as: SetIntegerField.self, for: feature)
        set(pointer(event), field, value)
    }

    /// Sets the event's location in its window's coordinates (`CGEventSetWindowLocation`).
    public static func setWindowLocation(_ event: CGEvent, _ point: CGPoint) throws {
        let set = try PrivateAPI.require("CGEventSetWindowLocation", as: SetWindowLocation.self, for: feature)
        set(pointer(event), point)
    }

    /// A Chromium-family app accepts background key events only with an authentication message
    /// (`SLSEventAuthenticationMessage`) attached. Call inside an autorelease pool that outlives the post.
    public static func attachAuthentication(_ event: CGEvent, pid: pid_t) throws {
        let feature = "Authenticated key input"
        let set = try PrivateAPI.require("SLEventSetAuthenticationMessage", as: SetAuthenticationMessage.self, for: feature)
        let factory = try authenticationFactory()
        let base = pointer(event)
        // __CGEvent is {CFRuntimeBase, uint32_t, SLSEventRecord *}; the record's offset has moved between releases.
        for offset in [24, 32, 16] {
            guard let record = base.load(fromByteOffset: offset, as: UnsafeMutableRawPointer?.self) else { continue }
            if let message = factory.make(factory.cls, factory.selector, record, pid, 0) {
                set(base, message.toOpaque())
            }
            return
        }
    }

    struct Factory {
        let cls: AnyClass
        let selector: Selector
        let make: AuthenticationFactory
    }

    static func authenticationFactory() throws -> Factory {
        let selector = NSSelectorFromString("messageWithEventRecord:pid:version:")
        guard PrivateAPI.enabled, let cls = NSClassFromString("SLSEventAuthenticationMessage"),
              let method = class_getClassMethod(cls, selector) else {
            throw HostError(.privateAPIUnavailable,
                            "Authenticated key input needs SLSEventAuthenticationMessage, which this macOS (\(MacOS.versionString)) lacks",
                            details: ["symbol": "SLSEventAuthenticationMessage"])
        }
        return Factory(cls: cls, selector: selector, make: unsafeBitCast(method_getImplementation(method), to: AuthenticationFactory.self))
    }

    /// Whether the authentication message can be made on this macOS.
    public static var authenticationAvailable: Bool {
        PrivateAPI.isAvailable("SLEventSetAuthenticationMessage") && (try? authenticationFactory()) != nil
    }

    // MARK: Processes

    /// The front process, read from the window server rather than AppKit's cache.
    public static func frontProcess() throws -> PSN {
        let get = try PrivateAPI.require("_SLPSGetFrontProcess", as: GetFrontProcess.self, for: feature)
        var psn = PSN()
        guard withUnsafeMutableBytes(of: &psn, { get($0.baseAddress!) }) == 0 else {
            throw HostError(.internalError, "The window server did not name a front process")
        }
        return psn
    }

    /// The pid behind a process serial number, or nil.
    public static func pid(of psn: PSN) -> pid_t? {
        guard let get = PrivateAPI.symbol("GetProcessPID", as: ProcessPID.self) else { return nil }
        var pid: pid_t = 0
        return withUnsafeBytes(of: psn) { get($0.baseAddress!, &pid) } == 0 && pid > 0 ? pid : nil
    }

    /// The frontmost app's pid from the window server, or nil when it cannot be read.
    public static func frontPID() -> pid_t? {
        guard let psn = try? frontProcess() else { return nil }
        return pid(of: psn)
    }

    /// The process serial number of a pid (`GetProcessForPID`).
    public static func process(for pid: pid_t) throws -> PSN {
        let get = try PrivateAPI.require("GetProcessForPID", as: ProcessForPID.self, for: feature)
        var psn = PSN()
        guard withUnsafeMutableBytes(of: &psn, { get(pid, $0.baseAddress!) }) == 0 else {
            throw HostError(.targetUnavailable, "No process serial number for process \(pid)")
        }
        return psn
    }

    /// The process that owns a window: through its window-server connection when possible, else by pid.
    public static func process(owning window: UInt32, pid: pid_t) throws -> PSN {
        if let connection = PrivateAPI.symbol("CGSMainConnectionID", as: MainConnection.self),
           let ownerOf = PrivateAPI.symbol("SLSGetWindowOwner", as: WindowOwner.self),
           let psnOf = PrivateAPI.symbol("SLSGetConnectionPSN", as: ConnectionPSN.self) {
            var owner: UInt32 = 0
            var psn = PSN()
            if ownerOf(connection(), window, &owner) == 0, owner != 0,
               withUnsafeMutableBytes(of: &psn, { psnOf(owner, $0.baseAddress!) }) == 0 { return psn }
        }
        return try process(for: pid)
    }

    // MARK: Focus without raise

    /// The event record that makes `window` key (or not) inside its process without raising it or
    /// changing the front app. The layout is the window server's; arc-cua and yabai use the same bytes.
    public static func focusRecord(window: UInt32, focused: Bool) -> [UInt8] {
        var record = [UInt8](repeating: 0, count: 0xF8)
        record[0x04] = 0xF8
        record[0x08] = 0x0D
        withUnsafeBytes(of: window.littleEndian) { record.replaceSubrange(0x3C..<0x40, with: $0) }
        record[0x8A] = focused ? 0x01 : 0x02
        return record
    }

    /// Sends an event record to a process (`SLPSPostEventRecordTo`); true when the window server took it.
    @discardableResult
    public static func send(_ record: [UInt8], to psn: PSN) throws -> Bool {
        let post = try PrivateAPI.require("SLPSPostEventRecordTo", as: PostEventRecord.self, for: feature)
        return withUnsafeBytes(of: psn) { p in record.withUnsafeBufferPointer { post(p.baseAddress!, $0.baseAddress!) } } == 0
    }

    /// Brings a process and one of its windows to the front (`_SLPSSetFrontProcessWithOptions`, user-generated).
    public static func setFrontProcess(_ psn: PSN, window: UInt32?) throws -> Bool {
        let set = try PrivateAPI.require("_SLPSSetFrontProcessWithOptions", as: SetFrontProcess.self, for: "Restoring the front app")
        let userGenerated: UInt32 = 0x200
        return withUnsafeBytes(of: psn) { set($0.baseAddress!, window ?? 0, userGenerated) } == 0
    }
}
