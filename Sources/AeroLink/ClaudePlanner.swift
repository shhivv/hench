import Darwin
import Foundation
import HostKit

/// What the planner reports as it runs, read from Claude Code's stream-json output.
public enum PlannerUpdate: Equatable, Sendable {
    /// Whether Aero's MCP server connected.
    case started(aeroConnected: Bool)
    case textStarted(id: String)
    case textDelta(id: String, text: String)
    /// The block's whole text, when it ends.
    case textEnded(id: String, text: String)
    case toolStarted(id: String, name: String, input: JSONValue)
    case toolFinished(id: String, output: String, isError: Bool)
    /// The run's final answer, or why it failed.
    case finished(result: String?, error: String?)
}

/// Reads Claude Code's `--output-format stream-json --include-partial-messages` lines into updates. Text streams
/// from partial messages; tool calls come from whole assistant messages, so their input is complete.
public struct PlannerStreamParser: Sendable {
    private var messageID = ""
    private var textBlocks: [Int: (id: String, text: String)] = [:]
    private var streamedMessages: Set<String> = []
    private var toolsSeen: Set<String> = []
    private var finished = false

    public init() {}

    public var didFinish: Bool { finished }

    public mutating func consume(_ line: String) -> [PlannerUpdate] {
        guard let data = line.data(using: .utf8), let object = try? JSONDecoder().decode(JSONValue.self, from: data) else { return [] }
        switch object["type"]?.stringValue {
        case "system" where object["subtype"]?.stringValue == "init":
            let servers = object["mcp_servers"]?.arrayValue ?? []
            let aero = servers.contains { $0["name"]?.stringValue == "aero" && $0["status"]?.stringValue == "connected" }
            return [.started(aeroConnected: aero)]
        case "stream_event":
            return streamEvent(object["event"] ?? .null)
        case "assistant":
            return assistant(object["message"] ?? .null)
        case "user":
            return toolResults(object["message"] ?? .null)
        case "result":
            finished = true
            let success = object["subtype"]?.stringValue == "success" && object["is_error"]?.boolValue != true
            let result = object["result"]?.stringValue
            if success { return [.finished(result: result, error: nil)] }
            let errors = object["errors"]?.arrayValue?.compactMap(\.stringValue).joined(separator: " ")
            return [.finished(result: nil, error: Self.failureText(subtype: object["subtype"]?.stringValue, result: result, errors: errors))]
        default:
            return []
        }
    }

    private mutating func streamEvent(_ event: JSONValue) -> [PlannerUpdate] {
        switch event["type"]?.stringValue {
        case "message_start":
            messageID = event["message"]?["id"]?.stringValue ?? UUID().uuidString
            textBlocks = [:]
            return []
        case "content_block_start":
            guard let index = event["index"]?.intValue, event["content_block"]?["type"]?.stringValue == "text" else { return [] }
            let id = "\(messageID)-\(index)"
            textBlocks[index] = (id, "")
            streamedMessages.insert(messageID)
            return [.textStarted(id: id)]
        case "content_block_delta":
            guard let index = event["index"]?.intValue, event["delta"]?["type"]?.stringValue == "text_delta",
                  let text = event["delta"]?["text"]?.stringValue, var block = textBlocks[index] else { return [] }
            block.text += text
            textBlocks[index] = block
            return [.textDelta(id: block.id, text: text)]
        case "content_block_stop":
            guard let index = event["index"]?.intValue, let block = textBlocks.removeValue(forKey: index) else { return [] }
            return [.textEnded(id: block.id, text: block.text)]
        default:
            return []
        }
    }

    private mutating func assistant(_ message: JSONValue) -> [PlannerUpdate] {
        let id = message["id"]?.stringValue ?? UUID().uuidString
        var updates: [PlannerUpdate] = []
        for (index, block) in (message["content"]?.arrayValue ?? []).enumerated() {
            switch block["type"]?.stringValue {
            case "tool_use":
                guard let toolID = block["id"]?.stringValue, toolsSeen.insert(toolID).inserted else { continue }
                updates.append(.toolStarted(id: toolID, name: block["name"]?.stringValue ?? "tool", input: block["input"] ?? [:]))
            case "text" where !streamedMessages.contains(id):
                // Partial messages were not streamed for this one: show its text whole.
                let text = block["text"]?.stringValue ?? ""
                guard !text.isEmpty else { continue }
                let blockID = "\(id)-\(index)"
                updates += [.textStarted(id: blockID), .textDelta(id: blockID, text: text), .textEnded(id: blockID, text: text)]
            default:
                continue
            }
        }
        return updates
    }

    private func toolResults(_ message: JSONValue) -> [PlannerUpdate] {
        (message["content"]?.arrayValue ?? []).compactMap { block in
            guard block["type"]?.stringValue == "tool_result", let id = block["tool_use_id"]?.stringValue else { return nil }
            let output: String
            if let text = block["content"]?.stringValue {
                output = text
            } else {
                output = (block["content"]?.arrayValue ?? []).compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }
                    .joined(separator: "\n")
            }
            return .toolFinished(id: id, output: output, isError: block["is_error"]?.boolValue == true)
        }
    }

    static func failureText(subtype: String?, result: String?, errors: String?) -> String {
        switch subtype {
        case "error_max_turns": return "The task took more steps than allowed and was stopped."
        case "error_during_execution":
            return errors.flatMap { $0.isEmpty ? nil : $0 } ?? result ?? "Claude stopped with an error."
        default:
            return errors.flatMap { $0.isEmpty ? nil : $0 } ?? result ?? "Claude stopped with an error."
        }
    }
}

/// Where the planner runs, and with what.
public struct PlannerConfiguration: Sendable {
    /// Claude Code's `claude` executable.
    public var claudePath: String
    /// Aero's own executable: the planner reaches Aero SDK through `Aero mcp`.
    public var aeroExecutable: String
    public var model: String
    public var workingDirectory: URL
    /// An Anthropic API key to use instead of the Claude subscription Claude Code is signed in with.
    public var apiKey: String?

    public init(claudePath: String, aeroExecutable: String, model: String = "claude-opus-5-5", workingDirectory: URL, apiKey: String? = nil) {
        self.claudePath = claudePath; self.aeroExecutable = aeroExecutable; self.model = model
        self.workingDirectory = workingDirectory; self.apiKey = apiKey
    }

    /// Tools the phone's planner may use: those that read and act through apps and the browser, where policy sees
    /// what each does and asks the person about risky ones.
    public static let allowedTools = [
        "act", "app_hide", "app_open", "app_profile", "app_quit", "app_unhide", "apps", "browser_open_tab", "browser_tabs",
        "calendar_create_event", "calendar_events", "click_at", "clipboard_read", "clipboard_write", "commands", "contacts_search",
        "defaults_read", "drag", "file_list", "file_mkdir", "file_read", "file_search", "file_stat", "file_write", "host_status",
        "observe", "open_url", "press", "read_text", "release", "reminders_create", "reminders_list", "run_command", "screenshot",
        "script_commands", "scroll_at", "settle", "shortcuts_list", "status", "system_state", "type_text", "wait", "windows",
    ]

    /// Tools it never gets: their effect is invisible to policy (shell, raw scripts, page JavaScript, shortcuts), they
    /// would grant risks, or they manage tasks the phone does not use.
    public static let deniedTools = [
        "browser_close_tab", "cancel_task", "defaults_write", "file_move", "file_trash", "get_task", "list_tasks", "respond_task",
        "run_script", "run_task", "safari_js", "script_call", "session_allow_risks", "session_cleanup", "shell_run", "shortcuts_run",
        "undo_task",
    ]

    static let systemPrompt = """
    You are Aero, a personal assistant that does things on the user's Mac for them. The user is on their phone, away \
    from the Mac; they see your messages and each step you take, and a live picture of the window you are working in.

    Use the Aero tools to work in the user's own apps and browser, where they are already signed in. Usually: open or \
    find the app, observe its window, act on elements, observe again to check. Prefer act on observed elements; use \
    screenshot, read_text and click_at only for what observe does not show. Work in the background: Aero does not \
    need the app in front.

    An action that sends, buys, deletes or closes asks the user on their phone before it happens. When the task \
    calls for one, just do it; do not ask for confirmation in your reply first. If the user declines, stop and say so.

    Never type a password or payment details the user did not give you. If something needs the user (a sign-in, a \
    code, a choice only they can make), stop and ask in one short question.

    Keep replies short: the phone shows your steps. End with one or two plain sentences saying what you did and \
    what happened. No headings or lists unless the answer is a list.
    """

    /// The command line, without the request (that goes to standard input).
    func arguments(session: String, resume: Bool) -> [String] {
        let mcp = #"{"mcpServers":{"aero":{"type":"stdio","command":"\#(aeroExecutable.jsonEscaped)","args":["mcp"]}}}"#
        var arguments = [
            "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--model", model, "--tools", "", "--strict-mcp-config", "--mcp-config", mcp,
            "--permission-mode", "dontAsk", "--setting-sources", "",
            "--system-prompt", Self.systemPrompt,
        ]
        arguments += ["--allowedTools"] + Self.allowedTools.map { "mcp__aero__\($0)" }
        arguments += ["--disallowedTools"] + Self.deniedTools.map { "mcp__aero__\($0)" }
        arguments += resume ? ["--resume", session] : ["--session-id", session]
        return arguments
    }

    func environment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let paths = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        environment["PATH"] = (paths + (environment["PATH"]?.split(separator: ":").map(String.init) ?? [])).uniqued().joined(separator: ":")
        environment["HOME"] = home
        // An approval can take the person a few minutes; the tool call must outlast it.
        environment["MCP_TOOL_TIMEOUT"] = "900000"
        environment["MCP_TIMEOUT"] = "60000"
        environment.removeValue(forKey: "CLAUDECODE")
        environment.removeValue(forKey: "CLAUDE_CODE_ENTRYPOINT")
        if let apiKey, !apiKey.isEmpty {
            environment["ANTHROPIC_API_KEY"] = apiKey
        } else {
            // The person's Claude subscription, through Claude Code's own sign-in.
            environment.removeValue(forKey: "ANTHROPIC_API_KEY")
        }
        return environment
    }
}

/// One run of Claude Code in its own process group, so stopping it also stops the MCP bridge it started.
public final class PlannerProcess: @unchecked Sendable {
    public let pid: pid_t
    private let output: FileHandle
    private let errors: FileHandle
    private let lock = NSLock()
    private var stderrTail = Data()
    private var stopRequested = false

    /// Starts `claude` with the request on standard input.
    public init(configuration: PlannerConfiguration, request: String, session: String, resume: Bool) throws {
        try FileManager.default.createDirectory(at: configuration.workingDirectory, withIntermediateDirectories: true)
        var input: [Int32] = [0, 0], out: [Int32] = [0, 0], err: [Int32] = [0, 0]
        guard pipe(&input) == 0, pipe(&out) == 0, pipe(&err) == 0 else { throw LinkError("internal", "No pipes for the planner") }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, input[0], 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_adddup2(&actions, err[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, configuration.workingDirectory.path)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own group (stopped together), no descriptor of Aero's leaks into it, and signals as a fresh process has
        // them: the spawning thread (a GCD or Swift concurrency worker) blocks most, and a child would inherit that
        // mask and ignore the SIGINT and SIGTERM that stop it gracefully.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK
                                                    | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&attributes, 0)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)

        let argv = ([configuration.claudePath] + configuration.arguments(session: session, resume: resume)).map { strdup($0) } + [nil]
        let envp = configuration.environment().map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, configuration.claudePath, &actions, &attributes, argv, envp)
        close(input[0]); close(out[1]); close(err[1])
        guard status == 0 else {
            close(input[1]); close(out[0]); close(err[0])
            throw LinkError("planner_unavailable", "Claude Code could not be started (\(String(cString: strerror(status)))).")
        }
        self.pid = pid
        output = FileHandle(fileDescriptor: out[0], closeOnDealloc: true)
        errors = FileHandle(fileDescriptor: err[0], closeOnDealloc: true)
        let requestHandle = FileHandle(fileDescriptor: input[1], closeOnDealloc: true)
        DispatchQueue.global().async {
            try? requestHandle.write(contentsOf: Data(request.utf8))
            try? requestHandle.close()
        }
        errors.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else { return }
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self.lock.withLock {
                self.stderrTail.append(chunk)
                if self.stderrTail.count > 8192 { self.stderrTail = self.stderrTail.suffix(8192) }
            }
        }
    }

    /// Standard output, line by line.
    public var lines: AsyncLineSequence<FileHandle.AsyncBytes> { output.bytes.lines }

    /// The end of standard error, for explaining a failure.
    public var errorText: String {
        lock.withLock { String(decoding: stderrTail, as: UTF8.self) }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var wasStopped: Bool { lock.withLock { stopRequested } }

    /// Waits for the process to exit; returns its exit status.
    public func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var status: Int32 = 0
                while waitpid(self.pid, &status, 0) == -1 && errno == EINTR {}
                continuation.resume(returning: status)
            }
        }
    }

    /// Asks the group to stop (SIGINT, as Ctrl-C would), then insists.
    public func stop() {
        lock.withLock { stopRequested = true }
        let group = pid
        killpg(group, SIGINT)
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { killpg(group, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { killpg(group, SIGKILL) }
    }
}

/// Finding and checking Claude Code.
public enum ClaudeCode {
    /// The `claude` executable: the usual install places, then the login shell's PATH.
    public static func locate() -> String? {
        let home = NSHomeDirectory()
        let candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                          "\(home)/.npm-global/bin/claude", "\(home)/.bun/bin/claude"]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return found }
        guard let output = run("/bin/zsh", ["-lc", "command -v claude"], timeout: 5) else { return nil }
        let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// Whether Claude Code is signed in (`claude auth status`), and with what.
    public static func signedIn(_ claude: String) -> (signedIn: Bool, method: String?) {
        guard let output = run(claude, ["auth", "status"], timeout: 15),
              let data = output.data(using: .utf8),
              let status = try? JSONDecoder().decode(JSONValue.self, from: data) else { return (false, nil) }
        return (status["loggedIn"]?.boolValue == true, status["authMethod"]?.stringValue)
    }

    /// Runs a short command and returns its standard output, or nil if it failed or took too long.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        environment.removeValue(forKey: "CLAUDECODE")
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let done = DispatchSemaphore(value: 0)
        var data = Data()
        DispatchQueue.global().async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}

extension String {
    var jsonEscaped: String {
        var escaped = ""
        for scalar in unicodeScalars {
            switch scalar {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            default:
                if scalar.value < 0x20 { escaped += String(format: "\\u%04x", scalar.value) } else { escaped.unicodeScalars.append(scalar) }
            }
        }
        return escaped
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
