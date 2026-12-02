import Foundation
import HostKit

/// Writes redacted training traces, one JSONL file per task. Off unless `TracesEnabled`; nothing is sent
/// anywhere, and the folder is excluded from backups so traces stay on this Mac.
public struct TraceRecorder: Sendable {
    public let enabled: Bool
    public let root: URL

    public init(root: URL = HostPaths.traces, enabled: Bool) {
        self.root = root
        self.enabled = enabled
    }

    /// A recorder that records nothing.
    public static let off = TraceRecorder(root: HostPaths.traces, enabled: false)

    /// The trace file for a task.
    public func url(for taskID: String) -> URL {
        root.appendingPathComponent(HostPaths.safeName(taskID) + ".jsonl")
    }

    /// Append one step, with every secret replaced. Does nothing when traces are off.
    public func record(_ step: TraceStep, secrets: [String] = []) {
        guard enabled else { return }
        do {
            try prepareRoot()
            let redacted = Redaction.redact(try JSONValue.encode(step), secrets: secrets)
            try JSONLinesFile.append(redacted, to: url(for: step.taskID))
        } catch {
            HostLog.logger("engine").error("Trace for \(step.taskID, privacy: .public) not written: \(String(describing: error), privacy: .public)")
        }
    }

    /// Every step recorded for a task.
    public func steps(for taskID: String) -> [TraceStep] {
        (try? JSONLinesFile.decode(TraceStep.self, from: url(for: taskID))) ?? []
    }

    private func prepareRoot() throws {
        guard !FileManager.default.fileExists(atPath: root.path) else { return }
        try HostPaths.ensureDirectory(root)
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
