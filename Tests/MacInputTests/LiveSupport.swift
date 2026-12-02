import AppKit
import ApplicationServices
import HostKit
import MacSystem
import XCTest
@testable import MacInput

/// An app instance a live test starts itself (`open -n -g -F`, window restoration off) and quits afterwards.
/// It is found by a unique tag in its arguments, so instances other tests start at the same time are never
/// mistaken for it.
final class LiveApp {
    let pid: pid_t
    let name: String

    init(_ name: String, document: URL? = nil) throws {
        let tag = "thirdhand-macinput-\(UUID().uuidString)"
        var arguments = ["-n", "-g", "-F", "-a", name]
        if let document { arguments.append(document.path) }
        arguments += ["--args", "-ApplePersistenceIgnoreState", "YES", "-ThirdHandLiveTag", tag]
        _ = try LiveApp.run("/usr/bin/open", arguments)
        self.name = name
        self.pid = try XCTUnwrap(LiveApp.poll(timeout: 15) { LiveApp.pid(tagged: tag) }, "\(name) did not start")
    }

    var app: AXElement {
        let app = AXElement.application(pid)
        app.setMessagingTimeout(1)
        return app
    }

    /// The app's largest window on a display, from the window server, and its accessibility element when
    /// accessibility shows windows (it hides them while the screen is locked).
    func window(timeout: Double = 10) throws -> (element: AXElement?, info: WindowInfo) {
        let info = try XCTUnwrap(LiveApp.poll(timeout: timeout) {
            WindowServer.onScreenWindows().filter { $0.pid == self.pid && $0.layer == 0 && ($0.bounds?.area ?? 0) > 10_000 }
                .max { ($0.bounds?.area ?? 0) < ($1.bounds?.area ?? 0) }
        }, "\(name) showed no window")
        let element = LiveApp.poll(timeout: ProtectedProcesses.screenLocked ? 0.5 : 5) {
            self.app.elements(kAXWindowsAttribute).first { $0.windowID == info.windowID }
        }
        return (element, info)
    }

    func quit() {
        guard let running = NSRunningApplication(processIdentifier: pid) else { return }
        running.terminate()
        if LiveApp.poll(timeout: 5, { running.isTerminated ? true : nil }) == nil { running.forceTerminate() }
    }

    static func run(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    static func pid(tagged tag: String) -> pid_t? {
        let listing = (try? run("/bin/ps", ["-axo", "pid=,args="])) ?? ""
        guard let line = listing.split(separator: "\n").first(where: { $0.contains(tag) }) else { return nil }
        return pid_t(line.trimmingCharacters(in: .whitespaces).split(separator: " ")[0])
    }

    /// Polls every 20 ms: live tests wait on another process, which posts nothing this one can wait on.
    static func poll<T>(timeout: Double, _ body: () -> T?) -> T? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let value = body() { return value }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        } while Date() < deadline
        return nil
    }

    /// Depth-first search of an element's subtree.
    static func find(in root: AXElement, limit: Int = 2000, where match: (AXElement) -> Bool) -> AXElement? {
        var stack = [root]
        var seen = 0
        while let element = stack.popLast(), seen < limit {
            seen += 1
            if match(element) { return element }
            stack.append(contentsOf: element.children.reversed())
        }
        return nil
    }
}

/// The user's front app and pointer, sampled around each action: arc-cua's background guarantee is that
/// neither changes.
struct UserState: Equatable {
    var front: pid_t?
    var serverFront: pid_t?
    var pointer: CGPoint

    static func sample() -> UserState {
        // NSWorkspace learns of activations on the main run loop, which a test blocks.
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        return UserState(front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                         serverFront: SkyLight.frontPID(), pointer: CGEvent(source: nil)?.location ?? .zero)
    }

    /// Seconds since the user's own mouse or trackpad last did anything (the host's input does not count).
    static func secondsSincePhysicalMouse() -> Double {
        [CGEventType.mouseMoved, .leftMouseDragged, .leftMouseDown, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }
}

/// Runs live actions, checking the background guarantee and timing each one.
final class LiveRecorder {
    let target: pid_t
    var notes: [String] = []
    var timings: [(String, Double)] = []

    init(target: pid_t) { self.target = target }

    @discardableResult
    func act<T>(_ label: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> T) rethrows -> T {
        let before = UserState.sample()
        let started = HostClock.nowMs()
        let result = try body()
        let elapsed = HostClock.elapsedMs(since: started)
        let after = UserState.sample()
        timings.append((label, elapsed))
        if after.front != before.front || after.serverFront != before.serverFront {
            if after.front == target || after.serverFront == target {
                XCTFail("\(label): the target took the front (\(before) -> \(after))", file: file, line: line)
            } else {
                notes.append("\(label): the front app changed to \(String(describing: after.front)), not the target: the user switched apps")
            }
        }
        if after.pointer != before.pointer {
            if UserState.secondsSincePhysicalMouse() <= elapsed / 1000 + 0.05 {
                notes.append("\(label): the pointer moved while the physical mouse was in use")
            } else {
                XCTFail("\(label): the pointer moved from \(before.pointer) to \(after.pointer)", file: file, line: line)
            }
        }
        return result
    }

    func report(_ test: String) {
        let lines = timings.map { "  \($0.0): \(String(format: "%.1f", $0.1)) ms" } + notes.map { "  note: \($0)" }
        print("[live] \(test)\n" + lines.joined(separator: "\n"))
    }
}
