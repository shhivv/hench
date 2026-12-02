import Foundation
import HostKit
import UniformTypeIdentifiers

/// A shortcut in the user's library.
public struct ShortcutInfo: Codable, Hashable, Sendable {
    public var name: String
    public var identifier: String?
    /// The folder's name, or nil when the shortcut is in no folder (or folders were not read).
    public var folder: String?
}

/// A folder in the user's shortcut library.
public struct ShortcutFolder: Codable, Hashable, Sendable {
    public var name: String
    public var identifier: String?
}

/// What to hand a shortcut as input.
public enum ShortcutInput: Sendable {
    case text(String)
    case json(JSONValue)
    /// Existing files, passed by path.
    case files([URL])
}

/// What a shortcut run produced.
public struct ShortcutRunResult: Sendable {
    /// Text and JSON output as such; other output as `{"path", "type", "bytes"}` of a file the caller owns.
    public var output: JSONValue
    public var elapsedMs: Double
    public var channel: ChannelUse { ChannelUse(.scripting, "shortcuts") }

    public var json: JSONValue { ["output": output, "elapsed_ms": .number(elapsedMs), "channel": "shortcuts"] }
}

/// Lists and runs the user's shortcuts through `/usr/bin/shortcuts`.
///
/// A run cannot be undone: a shortcut can do anything its actions do. Stopping a run at its timeout ends
/// the `shortcuts` tool; actions already handed to other apps may still finish.
public final class Shortcuts: Sendable {
    let executable: URL
    let ledger: LedgerRecorder?

    /// Uses /usr/bin/shortcuts; `ledger` receives `shortcut_run` entries.
    public convenience init(ledger: LedgerRecorder? = nil) {
        self.init(executable: URL(fileURLWithPath: "/usr/bin/shortcuts"), ledger: ledger)
    }

    init(executable: URL, ledger: LedgerRecorder?) {
        self.executable = executable
        self.ledger = ledger
    }

    /// Every shortcut with its identifier and, when `includeFolders`, its folder.
    public func list(includeFolders: Bool = true, timeout: TimeInterval = 30) async throws -> [ShortcutInfo] {
        let all = try await lines(["list", "--show-identifiers"], timeout: timeout).map { line -> ShortcutInfo in
            let (name, id) = Shortcuts.split(line)
            return ShortcutInfo(name: name, identifier: id, folder: nil)
        }
        guard includeFolders else { return all }
        var folderByID: [String: String] = [:]
        for folder in try await folders(timeout: timeout) {
            let key = folder.identifier ?? folder.name
            for line in try await lines(["list", "--folder-name", key, "--show-identifiers"], timeout: timeout) {
                let (name, id) = Shortcuts.split(line)
                folderByID[id ?? name] = folder.name
            }
        }
        return all.map { shortcut in
            var shortcut = shortcut
            shortcut.folder = folderByID[shortcut.identifier ?? shortcut.name]
            return shortcut
        }
    }

    /// The user's shortcut folders.
    public func folders(timeout: TimeInterval = 30) async throws -> [ShortcutFolder] {
        try await lines(["list", "--folders", "--show-identifiers"], timeout: timeout).map {
            let (name, id) = Shortcuts.split($0)
            return ShortcutFolder(name: name, identifier: id)
        }
    }

    /// Runs a shortcut by name or identifier. `outputType` is a UTI (`public.plain-text`, `public.json`,
    /// `public.png`). Recorded in the ledger as `shortcut_run`, with no undo.
    public func run(name: String, input: ShortcutInput? = nil, outputType: String? = nil, timeout: TimeInterval = 60) async throws -> ShortcutRunResult {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw HostError.invalidArguments("name is empty") }
        guard timeout > 0, timeout <= AppleEventRunner.maxTimeout else { throw HostError.invalidArguments("timeout must be between 0 and \(Int(AppleEventRunner.maxTimeout)) seconds") }
        if let outputType, UTType(outputType) == nil { throw HostError.invalidArguments("\(outputType) is not a known type identifier") }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("thirdhand-shortcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var keepWork = false
        defer { if !keepWork { try? FileManager.default.removeItem(at: work) } }

        let inputPaths = try Shortcuts.inputPaths(input, in: work)
        let outputURL = work.appendingPathComponent("output")
        let arguments = Shortcuts.runArguments(name: name, inputPaths: inputPaths, outputPath: outputURL.path, outputType: outputType)
        let start = HostClock.nowMs()
        let result = try await ProcessRunner.run(executable, arguments, timeout: timeout)
        let elapsed = HostClock.elapsedMs(since: start)

        let outcome = result.timedOut ? "timed_out" : result.cancelled ? "cancelled" : result.status == 0 ? "succeeded" : "failed"
        var subject: [String: JSONValue] = ["name": .string(name), "outcome": .string(outcome), "elapsed_ms": .number(elapsed)]
        if let outputType { subject["output_type"] = .string(outputType) }
        if let input { subject["input"] = .string(Shortcuts.kind(input)) }
        ledger?.record(LedgerEntry(kind: .shortcutRun, subject: subject, undo: nil, cleanupByDefault: false))
        HostLog.logger("scripting").info("Shortcut run \(outcome, privacy: .public) in \(elapsed, privacy: .public) ms")

        if result.timedOut { throw HostError(.timeout, "The shortcut did not finish within \(ScriptErrors.formatted(timeout)) s; it may still be running") }
        if result.cancelled { throw HostError(.cancelled, "Cancelled") }
        guard result.status == 0 else { throw Shortcuts.error(result, name: name) }
        let output = try Shortcuts.output(at: outputURL, type: outputType, keep: &keepWork)
        return ShortcutRunResult(output: output, elapsedMs: elapsed)
    }

    // MARK: Pieces

    /// Options first, then `--`, then the name, so a name starting with `-` is never read as an option.
    static func runArguments(name: String, inputPaths: [String], outputPath: String, outputType: String?) -> [String] {
        var arguments = ["run"]
        for path in inputPaths { arguments += ["--input-path", path] }
        arguments += ["--output-path", outputPath]
        if let outputType { arguments += ["--output-type", outputType] }
        return arguments + ["--", name]
    }

    static func inputPaths(_ input: ShortcutInput?, in work: URL) throws -> [String] {
        switch input {
        case nil: return []
        case .text(let text):
            let url = work.appendingPathComponent("input.txt")
            try Data(text.utf8).write(to: url)
            return [url.path]
        case .json(let json):
            let url = work.appendingPathComponent("input.json")
            try Data(json.jsonString().utf8).write(to: url)
            return [url.path]
        case .files(let urls):
            for url in urls where !url.isFileURL || !FileManager.default.fileExists(atPath: url.path) {
                throw HostError(.notFound, "No input file at \(url.path)")
            }
            return urls.map(\.path)
        }
    }

    static func kind(_ input: ShortcutInput) -> String {
        switch input {
        case .text: return "text"
        case .json: return "json"
        case .files(let urls): return "files:\(urls.count)"
        }
    }

    /// The output file as JSON: text or parsed JSON when it is that, otherwise a file left for the caller.
    static func output(at url: URL, type: String?, keep: inout Bool) throws -> JSONValue {
        guard let data = try? Data(contentsOf: url) else { return .null }
        let uti = type.flatMap { UTType($0) }
        if uti?.conforms(to: .json) ?? false, let json = try? JSONDecoder().decode(JSONValue.self, from: data) { return json }
        if uti == nil || uti!.conforms(to: .text), let text = String(data: data, encoding: .utf8) {
            return .string(text.hasSuffix("\n") ? String(text.dropLast()) : text)
        }
        keep = true
        return ["path": .string(url.path), "type": .string(type ?? "public.data"), "bytes": .number(Double(data.count))]
    }

    static func error(_ result: ProcessRunner.Output, name: String) -> HostError {
        let message = result.errorText.isEmpty ? "shortcuts exited with status \(result.status)" : result.errorText
        let details: [String: JSONValue] = ["name": .string(name), "status": .number(Double(result.status)), "stderr": .string(message)]
        let folded = message.replacingOccurrences(of: "\u{2019}", with: "'").lowercased()
        if folded.contains("couldn't find shortcut") || folded.contains("could not find shortcut") {
            return HostError(.notFound, "No shortcut named \(name)", details: details)
        }
        return HostError(.scriptError, message, details: details)
    }

    func lines(_ arguments: [String], timeout: TimeInterval) async throws -> [String] {
        let result = try await ProcessRunner.run(executable, arguments, timeout: timeout)
        if result.timedOut { throw HostError(.timeout, "shortcuts \(arguments.first ?? "") did not answer within \(ScriptErrors.formatted(timeout)) s") }
        if result.cancelled { throw HostError(.cancelled, "Cancelled") }
        guard result.status == 0 else { throw HostError(.scriptError, result.errorText.isEmpty ? "shortcuts exited with status \(result.status)" : result.errorText) }
        return result.text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    /// "Name (UUID)" into its parts; names may contain parentheses themselves.
    static func split(_ line: String) -> (name: String, identifier: String?) {
        guard line.hasSuffix(")"), let open = line.range(of: " (", options: .backwards) else { return (line, nil) }
        let id = String(line[open.upperBound..<line.index(before: line.endIndex)])
        guard UUID(uuidString: id) != nil else { return (line, nil) }
        return (String(line[..<open.lowerBound]), id)
    }
}
