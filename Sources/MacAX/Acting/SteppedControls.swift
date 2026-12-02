import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// Web sliders, steppers and date fields, which change only through their own handlers: AXIncrement and
/// AXDecrement run them, a written AXValue does not.
extension AXApp {
    static let maxSteps = 400
    static let dateParts = ["year", "month", "day"]

    /// Step a web slider or stepper to `value`; a slider finishes with arrow keys when its accessibility step is
    /// coarser than the gap left.
    func setBySteps(_ ref: AXElement, _ value: JSONValue, _ acting: Acting?) throws -> ChannelUse {
        guard let target = value.doubleValue ?? value.stringValue.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }) else {
            throw HostError.unsupported("\(value.jsonString()) is not a number for this control")
        }
        var current = Self.number(ref)
        for _ in 0..<Self.maxSteps {
            guard let now = current, abs(now - target) >= 1e-9 else { return ChannelUse(.accessibility, "ax.steps") }
            let action = now < target ? "AXIncrement" : "AXDecrement"
            AXUIElementPerformAction(ref.raw, action as CFString)
            guard let after = changedValue(ref, from: now), after != now else { break }  // At the end of its range.
            if (action == "AXIncrement" && after > target) || (action == "AXDecrement" && after < target) {
                // Stepped past it: step back, then close the gap with single key steps.
                AXUIElementPerformAction(ref.raw, (action == "AXIncrement" ? "AXDecrement" : "AXIncrement") as CFString)
                current = Self.number(ref)
                break
            }
            current = after
        }
        guard let reached = current, abs(reached - target) >= 1e-9 else { return ChannelUse(.accessibility, "ax.steps") }
        guard AXCF.string(ref.quick("AXRole")) == "AXSlider", let acting else {
            throw HostError.unsupported("The control stopped at \(Self.show(reached)), not \(Self.show(target))")
        }
        let input = try acting.requireInput("Finishing this slider's value")
        try? ref.write("AXFocused", kCFBooleanTrue)
        var now = reached
        var use = ChannelUse(.accessibility, "ax.steps")
        for _ in 0..<Self.maxSteps {
            if abs(now - target) < 1e-9 { break }
            use = try input.press(acting.target, chord: KeyChord(key: now < target ? "ARROW_RIGHT" : "ARROW_LEFT"))
            guard let after = changedValue(ref, from: now), after != now else {
                throw HostError.unsupported("The slider stopped at \(Self.show(now)), not \(Self.show(target))")
            }
            if (after - target) * (now - target) < 0 { break }  // Its keyboard step is coarser too; as close as it goes.
            now = after
        }
        return use
    }

    /// The control's value once it differs from `before` (pages update it a moment after a step, and announce it
    /// only to observers of the page), or its value after 150 ms.
    func changedValue(_ ref: AXElement, from before: Double?, timeoutMs: Double = 150) -> Double? {
        let deadline = HostClock.nowMs() + timeoutMs
        while true {
            let value = Self.number(ref)
            if value != before || HostClock.nowMs() >= deadline { return value }
            Thread.sleep(forTimeInterval: 0.003)
        }
    }

    /// Set a web date field from YYYY-MM-DD by stepping its year, month and day parts.
    func setWebDate(_ ref: AXElement, _ value: JSONValue) throws {
        let text = String(ValueCoercion.text(value).trimmingCharacters(in: .whitespaces).prefix(10))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: text) else { throw HostError.unsupported("\(value.jsonString()) is not a date like 2024-01-15") }
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        let fields = descendants(of: ref).filter { AXCF.string($0.quick("AXRole")) == "AXIncrementor" }
        let named = try datePartsByName(fields) ?? datePartsByBehaviour(fields)
        let wanted = ["year": parts.year ?? 0, "month": parts.month ?? 0, "day": parts.day ?? 0]
        // Year and month first: they decide how many days the month has.
        for name in Self.dateParts {
            guard let part = named[name] else { continue }
            if (Self.number(part) ?? 0) == 0 {
                AXUIElementPerformAction(part.raw, "AXIncrement" as CFString)  // An empty part takes a first value.
                _ = changedValue(part, from: 0)
            }
            _ = try setBySteps(part, .number(Double(wanted[name] ?? 0)), nil)
        }
    }

    /// A date field's parts by their English labels, when it has them.
    private func datePartsByName(_ parts: [AXElement]) -> [String: AXElement]? {
        let named = Dictionary(parts.map { ((AXCF.string($0.quick("AXDescription")) ?? "").lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        guard Self.dateParts.allSatisfy({ named[$0] != nil }) else { return nil }
        return named.filter { Self.dateParts.contains($0.key) }
    }

    /// Tell a date field's parts apart by how they step, in any language: an empty year takes the current year where
    /// month and day take 1; stepped past 12, a month wraps to 1 where a day goes on to 13.
    private func datePartsByBehaviour(_ parts: [AXElement]) throws -> [String: AXElement] {
        guard parts.count == 3 else { throw HostError.unsupported("This date field does not have three parts (year, month and day)") }
        var firsts: [Double] = []
        for part in parts {
            if (Self.number(part) ?? 0) == 0 { AXUIElementPerformAction(part.raw, "AXIncrement" as CFString) }
            firsts.append(changedValue(part, from: 0) ?? 0)
        }
        let years = zip(parts, firsts).filter { $0.1 > 31 }.map(\.0)
        guard years.count == 1, let year = years.first else {
            throw HostError.unsupported("Could not tell which part of this date field is the year")
        }
        let rest = parts.filter { $0 != year }
        var pastTwelve: [Double] = []
        for part in rest {
            _ = try setBySteps(part, 12, nil)
            AXUIElementPerformAction(part.raw, "AXIncrement" as CFString)
            pastTwelve.append(changedValue(part, from: 12) ?? 0)
        }
        guard pastTwelve.sorted() == [1, 13], let monthIndex = pastTwelve.firstIndex(of: 1) else {
            throw HostError.unsupported("Could not tell the month and day parts of this date field apart")
        }
        return ["year": year, "month": rest[monthIndex], "day": rest[1 - monthIndex]]
    }

    private func descendants(of ref: AXElement, depth: Int = 4) -> [AXElement] {
        var found: [AXElement] = []
        for child in timedElements(ref.quick("AXChildren")) {
            found.append(child)
            if depth > 1 { found += descendants(of: child, depth: depth - 1) }
        }
        return found
    }
}
