import AppKit
import ApplicationServices
import HostKit
import MacSystem
import XCTest
@testable import MacDisplay

/// A TextEdit instance of the test's own, on a temporary document, found by pid and document. Other tests on
/// this Mac run their own TextEdit instances at the same time; this never touches theirs or the user's.
final class LiveTextEdit {
    static let text = "Third Hand parking probe 4821"

    let pid: Int32
    let windowID: UInt32
    let directory: URL
    let token: String

    private init(pid: Int32, windowID: UInt32, directory: URL, token: String) {
        self.pid = pid; self.windowID = windowID; self.directory = directory; self.token = token
    }

    /// Why TextEdit cannot be driven now, if it cannot: while the screen is locked or the displays sleep it
    /// opens no document window (its window list holds only the app element).
    static var sessionUnusable: String? {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if (session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true { return "The screen is locked" }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return "The displays are asleep; run under `caffeinate -du`" }
        return nil
    }

    static func launch() throws -> LiveTextEdit {
        let token = "display-probe-" + UUID().uuidString.prefix(8).lowercased()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("thirdhand-\(token)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(token).txt")
        try "placeholder\n".write(to: file, atomically: true, encoding: .utf8)
        // The token in argv picks this instance out of everyone's TextEdits, even before its document opens.
        try run("/usr/bin/open", ["-n", "-g", "-F", "-a", "TextEdit", file.path, "--args", "-ApplePersistenceIgnoreState", "YES",
                                  "-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO", "-ThirdHandTestInstance", token])

        var pid: Int32?
        var window: AXElement?
        // Opening the document has taken over 20 s while the displays sleep.
        Poll.until(timeout: 45, interval: 0.25) {
            if pid == nil { pid = instance(token: token) }
            guard let pid else { return false }
            window = documentWindow(pid: pid, token: token)
            return window != nil
        }
        let app = LiveTextEdit(pid: pid ?? 0, windowID: window?.windowID ?? 0, directory: directory, token: token)
        do {
            guard pid != nil else { throw HostError(.timeout, "TextEdit did not start") }
            guard let window else { throw HostError(.timeout, "TextEdit did not open the test document") }
            guard app.windowID != 0 else { throw HostError(.windowNotFound, "TextEdit's window has no id") }
            try app.setText(text, in: window)
            // A window just opened can still be settling its size.
            var last: Rect?
            Poll.until(timeout: 3, interval: 0.3) {
                let now = WindowServer.window(app.windowID)?.bounds
                defer { last = now }
                return now != nil && now == last
            }
        } catch {
            app.quit()
            throw error
        }
        return app
    }

    func setText(_ text: String, in window: AXElement) throws {
        guard let area = Self.find(role: "AXTextArea", under: window, depth: 5) else { throw HostError(.elementNotFound, "No text area in TextEdit's window") }
        try area.set(kAXValueAttribute, to: text as CFString)
        guard Poll.until(timeout: 2, { area.string(kAXValueAttribute) == text }) else { throw HostError(.timeout, "The text did not take") }
    }

    /// Quits the instance (forcibly if it does not quit in time) and deletes the document.
    func quit() {
        if pid == 0, let started = Self.instance(token: token) { kill(started, SIGKILL) }
        if pid != 0, let app = NSRunningApplication(processIdentifier: pid) {
            app.terminate()
            if !Poll.until(timeout: 4, { app.isTerminated || kill(pid, 0) != 0 }) {
                app.forceTerminate()
                Poll.until(timeout: 2) { kill(pid, 0) != 0 }
            }
        }
        try? FileManager.default.removeItem(at: directory)
    }

    var frontmostIsMine: Bool {
        Poll.pause(0.05)  // Lets NSWorkspace catch up on this thread's run loop.
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    // MARK: Finding

    private static func documentWindow(pid: Int32, token: String) -> AXElement? {
        AppWindows.application(pid).elements(kAXWindowsAttribute).first { window in
            (window.string(kAXDocumentAttribute) ?? "").contains(token) || (window.title ?? "").contains(token)
        }
    }

    static func find(role: String, under element: AXElement, depth: Int) -> AXElement? {
        if element.role == role { return element }
        guard depth > 0 else { return nil }
        for child in element.children { if let found = find(role: role, under: child, depth: depth - 1) { return found } }
        return nil
    }

    /// The TextEdit started with this token in its arguments.
    private static func instance(token: String) -> Int32? {
        let output = (try? run("/usr/bin/pgrep", ["-f", "--", "ThirdHandTestInstance \(token)"], allowFailure: true)) ?? ""
        return output.split(separator: "\n").compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }.first
    }

    @discardableResult
    private static func run(_ path: String, _ arguments: [String], allowFailure: Bool = false) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0, !allowFailure { throw HostError(.commandFailed, "\(path) exited with \(process.terminationStatus)") }
        return String(decoding: data, as: UTF8.self)
    }
}
