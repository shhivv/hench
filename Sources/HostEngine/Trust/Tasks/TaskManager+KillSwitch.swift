import Foundation
import HostKit

extension TaskManager {
    /// Wire a kill switch to this manager: a trip stops every task, and the switch is armed only while tasks run.
    public func bind(to killSwitch: KillSwitch) {
        killSwitch.onTrip { [weak self] trip in
            Task { await self?.stopAll(for: trip) }
        }
        onActiveCountChange { killSwitch.setArmed($0 > 0) }
    }

    private func stopAll(for trip: KillSwitchTrip) {
        for id in killAll(trip.error) {
            audit(id, op: "kill_switch", status: "stopped", errorCode: HostError.Code.killed.rawValue,
                  detail: ["reason": .string(trip.reason.rawValue), "input": trip.input.map(JSONValue.string) ?? .null])
        }
    }
}
