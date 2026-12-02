import Foundation
import HostKit
import IOKit.ps
import IOKit.pwr_mgt

/// One battery (or UPS).
public struct BatteryInfo: Codable, Hashable, Sendable {
    public var name: String?
    public var percent: Int?
    public var charging: Bool?
    /// nil while the system is still estimating.
    public var minutesToEmpty: Int?
    public var minutesToFull: Int?

    enum CodingKeys: String, CodingKey {
        case name, percent, charging
        case minutesToEmpty = "minutes_to_empty", minutesToFull = "minutes_to_full"
    }
}

public struct PowerState: Codable, Hashable, Sendable {
    /// ac, battery, ups or unknown.
    public var source: String
    public var batteries: [BatteryInfo]
    public var lowPowerMode: Bool
    /// nominal, fair, serious or critical.
    public var thermalState: String

    enum CodingKeys: String, CodingKey {
        case source, batteries
        case lowPowerMode = "low_power_mode", thermalState = "thermal_state"
    }
}

extension SystemState {
    /// Power source, batteries, Low Power Mode and thermal pressure.
    public static func power() -> PowerState {
        var source = "unknown"
        var batteries: [BatteryInfo] = []
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            switch IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? {
            case "AC Power": source = "ac"
            case "Battery Power": source = "battery"
            case "UPS Power": source = "ups"
            default: break
            }
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
            for item in sources {
                guard let description = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any] else { continue }
                func minutes(_ key: String) -> Int? { (description[key] as? Int).flatMap { $0 >= 0 ? $0 : nil } }
                var percent: Int?
                if let current = description["Current Capacity"] as? Int, let max = description["Max Capacity"] as? Int, max > 0 {
                    percent = Int((Double(current) / Double(max) * 100).rounded())
                }
                batteries.append(BatteryInfo(
                    name: description["Name"] as? String, percent: percent, charging: description["Is Charging"] as? Bool,
                    minutesToEmpty: minutes("Time to Empty"), minutesToFull: minutes("Time to Full Charge")
                ))
            }
        }
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        return PowerState(source: source, batteries: batteries, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, thermalState: thermal)
    }
}

/// Keeps the Mac from idle sleep while a task runs (and, if asked, the display too). Released by `release()`
/// or when the object goes away, so a task that ends any way at all lets the Mac sleep again.
public final class PowerAssertion: @unchecked Sendable {
    public let reason: String
    private let id: IOPMAssertionID
    private let lock = NSLock()
    private var released = false

    /// Takes the assertion, named `reason` (shown by `pmset -g assertions`).
    public init(reason: String, preventDisplaySleep: Bool = false) throws {
        var id: IOPMAssertionID = 0
        let type = preventDisplaySleep ? "PreventUserIdleDisplaySleep" : "PreventUserIdleSystemSleep"
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        guard result == kIOReturnSuccess else {
            throw HostError(.commandFailed, "Could not keep the Mac awake (IOKit error \(result))")
        }
        self.reason = reason
        self.id = id
    }

    deinit { release() }

    public var isHeld: Bool { lock.withLock { !released } }

    /// Lets the Mac sleep again. Safe to call more than once.
    public func release() {
        let first: Bool = lock.withLock {
            defer { released = true }
            return !released
        }
        if first { IOPMAssertionRelease(id) }
    }

    /// Names of this process's assertions, as the power manager lists them.
    static func heldNames(pid: Int32 = getpid()) -> [String] {
        var byProcess: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&byProcess) == kIOReturnSuccess,
              let all = byProcess?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return (all[NSNumber(value: pid)] ?? []).compactMap { $0["AssertName"] as? String }
    }
}
