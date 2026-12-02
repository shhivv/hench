import AppKit
import CoreGraphics
import Foundation
import HostKit
import MacSystem
import XCTest
@testable import MacAX

/// Live tests drive real apps: only with THIRDHAND_LIVE=1, only on instances they start themselves, in the
/// background, quit afterwards.
enum Live {
    static func require() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["THIRDHAND_LIVE"] == "1", "Live tests run only with THIRDHAND_LIVE=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "Accessibility is not granted to this process")
        // A locked screen hides every window from accessibility.
        try XCTSkipIf(ScreenLock.isLocked, "The screen is locked")
    }

    /// Measurements and other results worth reading in the test log.
    static func report(_ line: String) {
        FileHandle.standardError.write(Data("[MacAX live] \(line)\n".utf8))
    }

    /// Process ids of running processes with this executable name.
    static func pids(named name: String) -> Set<pid_t> {
        let output = run("/usr/bin/pgrep", ["-x", name])
        return Set(output.split(separator: "\n").compactMap { pid_t($0.trimmingCharacters(in: .whitespaces)) })
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Wait for a condition, polling: live tests wait on another process they do not observe.
    static func waitFor(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return condition()
    }

    static func temporaryDirectory(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("macax-\(name)-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// An app instance a test started (`open -n -g -F`): in the background, without restored windows.
final class LiveApp {
    let pid: pid_t
    let name: String

    private init(pid: pid_t, name: String) {
        self.pid = pid
        self.name = name
    }

    static func launch(_ app: String, process: String? = nil, document: URL? = nil) throws -> LiveApp {
        let name = process ?? app
        let before = Live.pids(named: name)
        var arguments = ["-n", "-g", "-F", "-a", app]
        if let document { arguments.append(document.path) }
        arguments += ["--args", "-ApplePersistenceIgnoreState", "YES"]
        Live.run("/usr/bin/open", arguments)
        var started: pid_t?
        _ = Live.waitFor(15) {
            started = Live.pids(named: name).subtracting(before).first
            return started != nil
        }
        guard let pid = started else { throw HostError(.targetUnavailable, "\(app) did not start") }
        let launched = LiveApp(pid: pid, name: name)
        // Ready once accessibility shows a window.
        let element = AXElement.application(pid)
        element.setMessagingTimeout(1)
        if !Live.waitFor(15, { !element.elements("AXWindows").isEmpty }) {
            launched.quit()
            throw HostError(.targetUnavailable, "\(app) showed no window")
        }
        return launched
    }

    /// Quit without saving: SIGTERM ends an AppKit app at once, with no dialog that could take the foreground.
    func quit() {
        AXAppRegistry.shared.release(pid)
        kill(pid, SIGTERM)
        if !Live.waitFor(5, { kill(pid, 0) != 0 }) { kill(pid, SIGKILL) }
    }
}

/// Input that only records what it was asked, to prove which actions went through accessibility.
final class RecordingInput: InputDelivering, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var calls: [String] { lock.withLock { recorded } }

    private func record(_ call: String, _ mechanism: String) -> ChannelUse {
        lock.withLock { recorded.append(call) }
        return ChannelUse(.processInput, mechanism)
    }

    func click(_ target: InputTarget, at point: Point, button: MouseButton, count: Int, modifiers: KeyModifiers) throws -> ChannelUse {
        record("click \(button.rawValue) x\(count) at \(Int(point.x)),\(Int(point.y))", "stub.click")
    }

    func drag(_ target: InputTarget, along path: [Point], modifiers: KeyModifiers) throws -> ChannelUse {
        record("drag \(path.count) points", "stub.drag")
    }

    func scroll(_ target: InputTarget, at point: Point, dx: Double, dy: Double) throws -> ChannelUse {
        record("scroll \(dx),\(dy)", "stub.scroll")
    }

    func press(_ target: InputTarget, chord: KeyChord) throws -> ChannelUse {
        record("press \(chord)", "stub.press")
    }

    func type(_ target: InputTarget, text: String) throws -> ChannelUse {
        record("type \(text.count) characters", "stub.type")
    }
}

/// Statistics for timings.
extension Array where Element == Double {
    var median: Double {
        guard !isEmpty else { return 0 }
        let sorted = self.sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }
}
