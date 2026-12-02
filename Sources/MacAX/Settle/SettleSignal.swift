import Foundation
import HostKit

/// A count that moves while an app reacts (its accessibility notifications). Settling waits on it rather than
/// polling: `wait` returns as soon as the count moves.
protocol SettleSignal: AnyObject {
    /// The count now; nil when the app's notifications cannot be watched.
    var count: Int? { get }
    /// Wait until the count differs from `value` or the monotonic deadline (ms) passes; the count then.
    func wait(whileCountIs value: Int, untilMs deadline: Double) -> Int?
    /// The clock deadlines are measured on.
    func nowMs() -> Double
}
