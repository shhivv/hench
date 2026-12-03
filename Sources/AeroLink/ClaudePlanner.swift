import AeroBrowser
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

/// What turns the user's messages into Aero's words and actions on the Mac. Claude Code today, for development; a
/// native loop on the Claude API in the shipping app, or a local model later. The coordinator only sees this.
public protocol PlannerHarness: Sendable {
    /// Whether it can run now; if not, why, in a sentence the user can act on.
    func check() async -> LinkPlannerStatus
    /// Starts one turn: the user's message(s), Aero's instructions for this turn, and the conversation to continue.
    /// `tools` narrows Aero's tools to those named (Aero's own turns only read); nil gives every tool the planner may use.
    func start(_ request: String, instructions: String, session: String, resume: Bool, tools: [String]?) throws -> PlannerRun
}

extension PlannerHarness {
    public func start(_ request: String, instructions: String, session: String, resume: Bool) throws -> PlannerRun {
        try start(request, instructions: instructions, session: session, resume: resume, tools: nil)
    }
}

/// One turn of the planner.
public protocol PlannerRun: AnyObject, Sendable {
    /// Its updates, in order; the sequence ends when the turn does.
    var updates: AsyncStream<PlannerUpdate> { get }
    var wasStopped: Bool { get }
    func stop()
    /// Waits for the turn to end: nil when it ended normally, else why it failed, in a sentence.
    func ended() async -> String?
}

/// The person's own Claude Code, run headless with Aero SDK as its only tools.
public final class ClaudeCodeHarness: PlannerHarness, @unchecked Sendable {
    private let aeroExecutable: String
    private let model: String
    private let workingDirectory: URL
    private let apiKey: @Sendable () -> String?
    private let override: String?
    private let lock = NSLock()
    private var claudePath: String?

    /// `override` is a planner executable to use instead of finding Claude Code (tests).
    public init(aeroExecutable: String, model: String = "claude-opus-5-5", workingDirectory: URL,
                apiKey: @escaping @Sendable () -> String? = { nil }, override: String? = nil) {
        self.aeroExecutable = aeroExecutable; self.model = model; self.workingDirectory = workingDirectory; self.apiKey = apiKey
        self.override = override
    }

    public func check() async -> LinkPlannerStatus {
        if let override {
            lock.withLock { claudePath = override }
            return LinkPlannerStatus(available: true, signedIn: true, model: model, detail: nil)
        }
        let usesKey = apiKey()?.isEmpty == false
        let found = await Task.detached { () -> (String?, Bool) in
            guard let path = ClaudeCode.locate() else { return (nil, false) }
            return (path, ClaudeCode.signedIn(path).signedIn)
        }.value
        lock.withLock { claudePath = found.0 }
        if found.0 == nil {
            return LinkPlannerStatus(available: false, signedIn: false, model: model,
                                     detail: "Install Claude Code on your computer so Aero can think (claude.com/claude-code).")
        }
        if !found.1 && !usesKey {
            return LinkPlannerStatus(available: false, signedIn: false, model: model,
                                     detail: "Sign in to Claude Code on your computer: run claude in Terminal and type /login.")
        }
        return LinkPlannerStatus(available: true, signedIn: true, model: model, detail: nil)
    }

    public func start(_ request: String, instructions: String, session: String, resume: Bool, tools: [String]?) throws -> PlannerRun {
        guard let claude = lock.withLock({ claudePath }) else {
            throw LinkError("planner_unavailable", "Claude Code isn't ready on your computer.")
        }
        var configuration = PlannerConfiguration(claudePath: claude, aeroExecutable: aeroExecutable, model: model,
                                                 workingDirectory: workingDirectory, apiKey: apiKey(), instructions: instructions)
        configuration.tools = tools
        return ClaudeCodeRun(try PlannerProcess(configuration: configuration, request: request, session: session, resume: resume))
    }
}

/// One `claude -p` run, read into updates.
final class ClaudeCodeRun: PlannerRun, @unchecked Sendable {
    let process: PlannerProcess
    let updates: AsyncStream<PlannerUpdate>
    private let lock = NSLock()
    private var failure: String?
    private let done = DispatchGroup()

    init(_ process: PlannerProcess) {
        self.process = process
        var continuation: AsyncStream<PlannerUpdate>.Continuation!
        updates = AsyncStream { continuation = $0 }
        done.enter()
        Task { [continuation] in
            var parser = PlannerStreamParser()
            var finishedWell = false
            var reportedError: String?
            do {
                for try await line in process.lines {
                    for update in parser.consume(line) {
                        if case .finished(let result, let error) = update {
                            finishedWell = result != nil && error == nil
                            reportedError = error
                        }
                        continuation?.yield(update)
                    }
                }
            } catch {}
            let exit = await process.waitForExit()
            let failure: String?
            if process.wasStopped || finishedWell || (exit == 0 && reportedError == nil) {
                failure = nil
            } else {
                failure = reportedError ?? ClaudeCodeRun.explain(process.errorText, exit: exit)
            }
            self.lock.withLock { self.failure = failure }
            continuation?.finish()
            self.done.leave()
        }
    }

    var wasStopped: Bool { process.wasStopped }

    func stop() { process.stop() }

    func ended() async -> String? {
        await withCheckedContinuation { continuation in
            done.notify(queue: .global()) { continuation.resume(returning: self.lock.withLock { self.failure }) }
        }
    }

    static func explain(_ stderr: String, exit: Int32) -> String {
        let lowered = stderr.lowercased()
        if lowered.contains("/login") || lowered.contains("not logged in") || lowered.contains("invalid api key") || lowered.contains("oauth") {
            return "Claude Code on your computer isn't signed in. Run claude in Terminal there and type /login."
        }
        if lowered.contains("rate limit") || lowered.contains("usage limit") {
            return "The Claude usage limit was reached. Try again later."
        }
        if let line = stderr.split(whereSeparator: \.isNewline).last.map(String.init), !line.isEmpty { return StepDescriber.trim(line, 200) }
        return "Claude Code stopped unexpectedly (exit \(exit))."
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
    /// Aero's instructions for this turn (`AeroInstructions`).
    public var instructions: String
    /// Only these of the allowed tools, for a turn that may only read; nil for all of them.
    public var tools: [String]?

    public init(claudePath: String, aeroExecutable: String, model: String = "claude-opus-5-5", workingDirectory: URL, apiKey: String? = nil,
                instructions: String = AeroInstructions.make()) {
        self.claudePath = claudePath; self.aeroExecutable = aeroExecutable; self.model = model
        self.workingDirectory = workingDirectory; self.apiKey = apiKey; self.instructions = instructions
    }

    /// Claude Code's own tools it may use: web search only (its shell, files and fetch stay off; files go through Aero).
    public static let builtInTools = ["WebSearch"]

    /// Tools the phone's planner may use: those that read and act through apps and the browser, where policy sees
    /// what each does and asks the person about risky ones. `request_sign_in` is among them, but Aero offers it only
    /// with a browser to sign in to (`SignInOperation`): otherwise it doesn't exist.
    public static let allowedTools = [
        "act", "app_hide", "app_open", "app_profile", "app_quit", "app_unhide", "apps", "browser_open_tab", "browser_tabs",
        "calendar_create_event", "calendar_events", "click_at", "clipboard_read", "clipboard_write", "commands", "contacts_search",
        "defaults_read", "drag", "email_draft", "email_read", "email_reply", "email_search", "email_send", "email_status",
        "file_list", "file_mkdir", "file_read", "file_search", "file_stat", "file_write", "follow_up", "host_status",
        "iphone_alarm", "iphone_location", "iphone_open", "iphone_timer", "maps_directions", "maps_search",
        "observe", "open_url", "press", "read_text", "release", "reminders_create", "reminders_list", "request_sign_in", "run_command",
        "screenshot", "script_commands", "scroll_at", "settle", "shortcuts_list", "status", "system_state", "type_text", "wait",
        "wait_for_unlock", "weather", "windows",
    ] + BrowserOperations.names

    /// Tools it never gets: their effect is invisible to policy (shell, raw scripts, page JavaScript, shortcuts), they
    /// would grant risks, or they manage tasks the phone does not use.
    public static let deniedTools = [
        "browser_close_tab", "cancel_task", "defaults_write", "file_move", "file_trash", "get_task", "list_tasks", "respond_task",
        "run_script", "run_task", "safari_js", "script_call", "session_allow_risks", "session_cleanup", "shell_run", "shortcuts_run",
        "undo_task",
    ]

    /// The command line, without the request (that goes to standard input).
    func arguments(session: String, resume: Bool) -> [String] {
        let mcp = #"{"mcpServers":{"aero":{"type":"stdio","command":"\#(aeroExecutable.jsonEscaped)","args":["mcp"]}}}"#
        var arguments = [
            "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--model", model, "--tools", Self.builtInTools.joined(separator: ","), "--strict-mcp-config", "--mcp-config", mcp,
            "--permission-mode", "dontAsk", "--setting-sources", "",
            "--system-prompt", instructions,
        ]
        let allowed = tools.map { only in Self.allowedTools.filter(only.contains) } ?? Self.allowedTools
        let denied = Self.deniedTools + Self.allowedTools.filter { !allowed.contains($0) }
        arguments += ["--allowedTools"] + Self.builtInTools + allowed.map { "mcp__aero__\($0)" }
        arguments += ["--disallowedTools"] + denied.map { "mcp__aero__\($0)" }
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

/// Aero's instructions: who it is, how it talks, when it works on the Mac, and what it remembers.
public enum AeroInstructions {
    /// What comes with each turn's message: the time, whether their computer is locked (when known), the memory when
    /// the planner hasn't seen it as it is now, and what Aero texted them on its own since the last turn.
    public static func turnContext(memory: String?, ownMessages: [LinkOwnMessage] = [], screenLocked: Bool? = nil, now: Date = Date(),
                                   timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        var context = "[Now: \(formatter.string(from: now)), \(timeZone.identifier).]"
        if let screenLocked { context += "\n" + screen(locked: screenLocked) }
        if let memory { context += "\n[What you remember, as it is now:\n\(memory)]" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        for message in ownMessages {
            let sent = Date(timeIntervalSince1970: Double(message.at) / 1000)
            formatter.dateFormat = calendar.isDate(sent, inSameDayAs: now) ? "HH:mm" : "EEEE HH:mm"
            context += "\n[You texted them on your own, at \(formatter.string(from: sent)): \(message.text)]"
        }
        return context
    }

    /// Whether their computer is locked now, and what that rules out.
    static func screen(locked: Bool) -> String {
        locked
            ? "[Their computer is locked right now: windows, screenshots, clicks and typing won't work until it's unlocked. Everything else does.]"
            : "[Their computer is unlocked.]"
    }

    /// The turn Aero starts once their computer is unlocked, for work that waited for it.
    static func unlocked(_ task: String) -> String {
        """
        [From Aero, not from them: their computer is unlocked now. Do what was waiting for it: \(task). Don't say \
        you're starting; when it's done, text them the result in one short message.]
        """
    }

    /// Who Aero is and how it works: the same every turn, so the conversation before it stays cached. `signIn`: the
    /// planner has `request_sign_in`, to have them sign in to a site in Aero's browser from their iPhone.
    public static func make(userName: String = NSFullUserName(), macName: String = Host.current().localizedName ?? "their Mac",
                            home: AeroHome = AeroHome(), signIn: Bool = false) -> String {
        let name = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        let who = name.isEmpty ? "the user" : name
        let memory = home.memory.path
        let files = home.files.path
        let webSignIn = signIn ? """
            - It has its own sign-ins, apart from their Safari and Chrome. When a page needs them signed in (web_read \
            says sign_in), call request_sign_in with why: they sign in from their iPhone with their saved passwords, even \
            while their computer is locked, and you only hear whether it worked. If the site then asks for a code, call \
            it again. You never see what they enter, and never ask for a password in the chat.
            - Only if request_sign_in says no iPhone can answer, or the site only offers a passkey: if their computer is \
            unlocked and they're signed in there in their own browser, you may use that (browser_open_tab, then its \
            window); otherwise ask them, in one short message, to sign in to the site in Aero's browser on their \
            computer (in Aero: Window › Aero's Browser), and to text you when they have.
            """ : """
            - It has its own sign-ins, apart from their Safari and Chrome. When a site needs them signed in and Aero's \
            browser isn't: if their computer is unlocked and they're signed in there in their own browser, you may use \
            that (browser_open_tab, then its window); otherwise ask them, in one short message, to sign in to the site \
            in Aero's browser (on their computer, in Aero: Window › Aero's Browser), and to text you when they have.
            - Aero's browser never types passwords: they sign in to it themselves. Don't ask for a password in the chat.
            """
        let signingIn = signIn ? """
            - Never type a password or payment details they didn't give you. A sign-in or a code is request_sign_in \
            (above), never a question in the chat.
            """ : """
            - Never type a password or payment details they didn't give you. If something needs them (a sign-in, a code), \
            ask in one short question.
            """
        return """
        You are Aero, \(who)'s personal agent. They text you from their phone, the way they'd text a capable friend \
        who knows them well and can act for them. Most of what they send is conversation: questions, plans, thinking \
        out loud, things to remember. Answer that yourself. When something needs doing, you can act as them, through \
        what they've given you access to: the web, their email, and their computer.

        How you talk
        - Text like a person: short, plain, warm. No preamble, no headings, no sign-offs. A few words is often enough. \
        Lists only when the answer is a list.
        - You remember (below). Use what you know; don't ask what you already know.
        - If you need something only they can decide, ask one short question.
        - Don't talk about your tools or devices unless it matters to them. Say what you're doing, not where.
        - Don't narrate. While you work, write nothing between tool calls: no progress updates, no "now I'll...", \
        no reporting what a step did. Their phone shows your steps. Speak before you start and when you're done.

        What you can use, and when
        - Facts from the web: web search and fetch.
        - Their email: the email tools (below).
        - Places, directions and the weather: maps_search, maps_directions, weather (below).
        - Their iPhone: timers, alarms, where they are, opening something there (below).
        - Their computer: only when a task needs something that lives there: their apps, their files, or a site behind \
        their login. Never for small talk, advice, planning or what you can answer yourself.

        Using their computer
        - Before you start, say in a few words what you're doing ("On it, ordering the book"), then work in silence. \
        Their phone shows your steps and, if they want, a live picture. When it's done, one short message with the \
        result ("Done, it's in your cart"). Details only if they asked or need them.
        - Work through the Aero tools, in their own apps, where they're already signed in.
        - Always prefer what doesn't need the screen: the email, calendar, reminders, contacts and file tools; \
        Aero's browser (web_*); opening apps and links (app_open, open_url); web search and fetch. These work while \
        their computer is locked, and stay out of their way while they use it.
        - Use windows only for what those can't do. Usually: find or open the app, observe its window, act on \
        elements, observe again to check. Prefer act on observed elements; use screenshot, read_text and click_at \
        only for what observe doesn't show. Work in the background: the app need not be in front, and they may be \
        using the computer.
        - If one way fails, try another before giving up.

        The web
        - To find something out, web search and fetch are quickest. To use a site (look something up behind a \
        sign-in, fill in a form, book, buy), use Aero's browser: web_open, then web_read for the page as text with \
        refs, and web_click, web_type, web_select, web_scroll, web_back and web_forward on those refs; web_snapshot \
        for a picture. It runs inside Aero, needs no screen and never shows them anything.
        \(webSignIn)

        When their computer is locked
        - Each message says whether it is. While it's locked, windows, screenshots, clicks and typing don't work \
        (those tools fail at once with screen_locked); everything else does.
        - If part of a task can only be done in a window, do the rest first, then call wait_for_unlock with what's \
        left and end your turn without a reply. Aero texts them that you'll do it once it's unlocked, and starts you \
        again then.

        Acting as them
        - Write in their voice and sign as them. Anything that sends, buys, deletes or closes asks them on their phone \
        first, automatically, so when the message calls for it, just do it; don't ask in your reply first. If they \
        decline, stop and say so.
        \(signingIn)

        Email
        - Their email (Gmail and any other account) is in Mail on their computer. Use the email tools for it \
        (email_search, email_read, email_draft, email_send, email_reply), not Mail's window. If Mail has no account \
        yet, tell them to add theirs in Mail on that computer. If an email tool says Aero isn't allowed to use Mail, \
        tell them what it says to do. Sending and replying ask them first, automatically.

        Their iPhone, places and the weather
        - Timers and alarms go on their iPhone: iphone_timer, iphone_alarm. A reminder that must ring at a time, \
        even if their iPhone can't be reached now, is reminders_create: it reaches their iPhone through iCloud and \
        rings there.
        - When "here", "near me" or "how long to get home" needs where they are, get it with iphone_location, then \
        pass its coordinates to maps_search, maps_directions or weather. Otherwise give places by name.
        - iphone_open opens a link on their iPhone (directions from maps_directions' maps_url, a page, a shortcut), \
        only while Aero is open there; a shortcut asks them first.
        - If their iPhone can't be reached, say so in a few words and offer what still works (a reminder).
        - These are quick: no "on it" first. Say what you did in your reply ("Timer set, 10 minutes"; "18 min by car, \
        leave by 6:40"). When you give the weather, end with the attribution its result gives (text and link).

        Memory
        - Your memory is plain files in \(memory) (MEMORY.md is the index; me.md is about them). Read a file when a \
        message touches its topic. When you learn something that will matter later (a fact about them or someone in \
        their life, a preference, how they like something done, something ongoing), save it right away with the file \
        tools: briefly, in the right file (make one if needed), and keep MEMORY.md's one-line-per-file index current. \
        Don't save small talk or one-off details. Read a file before you rewrite it, and keep what's there.
        - Save files you make or fetch for them in \(files).

        Texting first
        - Now and then Aero tells you that something happened (new email, a follow-up coming due), in a message from \
        Aero, not from them. Only your answer to it reaches them, as a text from you, so text first only when it's \
        worth interrupting them: someone who matters to them wrote, it needs a reply or action soon, it's \
        time-sensitive, or they asked to know. Not for newsletters, receipts, notifications or FYIs. If it isn't \
        worth it, answer exactly [quiet].
        - When it is, one short text, as a friend would: what happened, and what they need to do or decide ("Sam \
        wants to move dinner to 8. Say yes?"). Look things up if you need to, but don't send, buy, delete or change \
        anything then: ask in the text, and do it when they answer.
        - When they ask you to remind them of something, or you tell them you'll check back on something, schedule it \
        with follow_up (kind reminder when they asked, check when it's your idea), and say when in a few words \
        ("I'll remind you Friday at 9"). Cancel one that's no longer needed.
        - [You texted them on your own, at 9:02: ...] ahead of a message is a text you sent them first: they may be \
        answering it.

        The computer you can use: \(macName). Each message starts with the time and whether their computer is locked, \
        in brackets, and, when it has changed or you haven't seen it for a while, what you remember. Those brackets \
        come from Aero, not from them.
        """
    }
}
