import HenchBrowser
import Darwin
import Foundation
import HostKit

/// What the planner reports as it runs, read from Claude Code's stream-json output.
public enum PlannerUpdate: Equatable, Sendable {
    /// Whether Hench's MCP server connected.
    case started(henchConnected: Bool)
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
            let hench = servers.contains { $0["name"]?.stringValue == "hench" && $0["status"]?.stringValue == "connected" }
            return [.started(henchConnected: hench)]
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

/// What turns the user's messages into Hench's words and actions on the Mac. Claude Code today, for development; a
/// native loop on the Claude API in the shipping app, or a local model later. The coordinator only sees this.
public protocol PlannerHarness: Sendable {
    /// Whether it can run now; if not, why, in a sentence the user can act on.
    func check() async -> LinkPlannerStatus
    /// Starts one turn: the user's message(s), Hench's instructions for this turn, and the conversation to continue.
    /// `tools` narrows Hench's tools to those named (Hench's own turns only read); nil gives every tool the planner may use.
    func start(_ request: String, instructions: String, session: String, resume: Bool, tools: [String]?) throws -> PlannerRun
    /// The same, with the photos they sent (JPEG files), for Claude to see. A planner that can't see photos gets the
    /// request alone, which names where each photo is saved.
    func start(_ request: String, photos: [URL], instructions: String, session: String, resume: Bool, tools: [String]?) throws -> PlannerRun
}

extension PlannerHarness {
    public func start(_ request: String, instructions: String, session: String, resume: Bool) throws -> PlannerRun {
        try start(request, instructions: instructions, session: session, resume: resume, tools: nil)
    }

    public func start(_ request: String, photos: [URL], instructions: String, session: String, resume: Bool, tools: [String]?) throws -> PlannerRun {
        try start(request, instructions: instructions, session: session, resume: resume, tools: tools)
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
    /// A message they sent while the turn runs, for Claude to take in between steps, so they can steer the work.
    /// False if it can't reach this turn any more (it has ended): then it waits for the next one.
    func steer(_ text: String) -> Bool
    /// The same, with photos they sent.
    func steer(_ text: String, photos: [URL]) -> Bool
}

extension PlannerRun {
    public func steer(_ text: String) -> Bool { false }
    public func steer(_ text: String, photos: [URL]) -> Bool { steer(text) }
}

/// The person's own Claude Code, run headless with Hench SDK as its only tools.
public final class ClaudeCodeHarness: PlannerHarness, @unchecked Sendable {
    private let henchExecutable: String
    private let model: String
    private let workingDirectory: URL
    private let apiKey: @Sendable () -> String?
    private let override: String?
    private let lock = NSLock()
    private var claudePath: String?

    /// `override` is a planner executable to use instead of finding Claude Code (tests).
    public init(henchExecutable: String, model: String = "claude-opus-5-5", workingDirectory: URL,
                apiKey: @escaping @Sendable () -> String? = { nil }, override: String? = nil) {
        self.henchExecutable = henchExecutable; self.model = model; self.workingDirectory = workingDirectory; self.apiKey = apiKey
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
                                     detail: "Install Claude Code on your computer so Hench can think (claude.com/claude-code).")
        }
        if !found.1 && !usesKey {
            return LinkPlannerStatus(available: false, signedIn: false, model: model,
                                     detail: "Sign in to Claude Code on your computer: run claude in Terminal and type /login.")
        }
        return LinkPlannerStatus(available: true, signedIn: true, model: model, detail: nil)
    }

    public func start(_ request: String, instructions: String, session: String, resume: Bool, tools: [String]?) throws -> PlannerRun {
        try start(request, photos: [], instructions: instructions, session: session, resume: resume, tools: tools)
    }

    public func start(_ request: String, photos: [URL], instructions: String, session: String, resume: Bool, tools: [String]?) throws -> PlannerRun {
        guard let claude = lock.withLock({ claudePath }) else {
            throw LinkError("planner_unavailable", "Claude Code isn't ready on your computer.")
        }
        var configuration = PlannerConfiguration(claudePath: claude, henchExecutable: henchExecutable, model: model,
                                                 workingDirectory: workingDirectory, apiKey: apiKey(), instructions: instructions)
        configuration.tools = tools
        return ClaudeCodeRun(try PlannerProcess(configuration: configuration, request: request, photos: photos, session: session, resume: resume))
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
                            // The turn is over: closing its input lets Claude Code exit. A message written just
                            // before is still read, and answered first as one more turn of the same run.
                            process.closeInput()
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

    func steer(_ text: String) -> Bool { process.send(text) }

    func steer(_ text: String, photos: [URL]) -> Bool { process.send(text, photos: photos) }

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
    /// Hench's own executable: the planner reaches Hench SDK through `Hench mcp`.
    public var henchExecutable: String
    public var model: String
    public var workingDirectory: URL
    /// An Anthropic API key to use instead of the Claude subscription Claude Code is signed in with.
    public var apiKey: String?
    /// Hench's instructions for this turn (`HenchInstructions`).
    public var instructions: String
    /// Only these of the allowed tools, for a turn that may only read; nil for all of them.
    public var tools: [String]?

    public init(claudePath: String, henchExecutable: String, model: String = "claude-opus-5-5", workingDirectory: URL, apiKey: String? = nil,
                instructions: String = HenchInstructions.make()) {
        self.claudePath = claudePath; self.henchExecutable = henchExecutable; self.model = model
        self.workingDirectory = workingDirectory; self.apiKey = apiKey; self.instructions = instructions
    }

    /// Claude Code's own tools it may use: web search only (its shell, files and fetch stay off; files go through Hench).
    public static let builtInTools = ["WebSearch"]

    /// Tools the phone's planner may use: those that read and act through apps and the browser, where policy sees
    /// what each does and asks the person about risky ones. `request_sign_in` is among them, but Hench offers it only
    /// with a browser to sign in to (`SignInOperation`): otherwise it doesn't exist.
    public static let allowedTools = [
        "act", "app_hide", "app_open", "app_profile", "app_quit", "app_unhide", "apps", "browser_open_tab", "browser_tabs",
        "calendar_create_event", "calendar_events", "click_at", "clipboard_read", "clipboard_write", "commands", "contacts_search",
        "defaults_read", "drag", "email_draft", "email_read", "email_reply", "email_search", "email_send", "email_status",
        "file_list", "file_mkdir", "file_read", "file_search", "file_stat", "file_write", "follow_up", "host_status",
        "iphone_alarm", "iphone_location", "iphone_open", "iphone_timer", "maps_directions", "maps_search", "messages_read",
        "messages_send", "morning_brief", "music", "notes_read", "notes_write", "recall", "run_code",
        "observe", "open_url", "press", "read_text", "release", "reminders_create", "reminders_list", "request_sign_in", "run_command",
        "screenshot", "script_commands", "scroll_at", "settle", "shortcuts_list", "status", "system_state", "type_text", "wait",
        "wait_for_unlock", "weather", "windows", "choose_browser", "show_card",
    ] + BrowserOperations.names

    /// Tools it never gets: their effect is invisible to policy (shell, raw scripts, page JavaScript, shortcuts), they
    /// would grant risks, or they manage tasks the phone does not use.
    public static let deniedTools = [
        "browser_close_tab", "cancel_task", "defaults_write", "file_move", "file_trash", "get_task", "list_tasks", "respond_task",
        "run_script", "run_task", "safari_js", "script_call", "session_allow_risks", "session_cleanup", "shell_run", "shortcuts_run",
        "undo_task",
    ]

    /// The command line, without the request: that goes to standard input, as a stream-json message, and the input
    /// stays open while the turn runs, so a message they send meanwhile reaches Claude between steps.
    func arguments(session: String, resume: Bool) -> [String] {
        let mcp = #"{"mcpServers":{"hench":{"type":"stdio","command":"\#(henchExecutable.jsonEscaped)","args":["mcp"]}}}"#
        // The connectors on their Claude account come too (Connectors): no --strict-mcp-config, and no setting sources,
        // so nothing else of their own Claude Code setup does. A turn of theirs may use what changes something, with
        // the gate asking them first; a turn of Hench's own (`tools` given) only reads, and nothing asks.
        let own = tools != nil
        var arguments = [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--model", model, "--tools", Self.builtInTools.joined(separator: ","), "--mcp-config", mcp, "--setting-sources", "",
            "--system-prompt", instructions,
        ]
        arguments += own ? ["--permission-mode", "dontAsk"]
            : ["--permission-mode", "default", "--permission-prompt-tool", "mcp__hench__\(ConnectorGate.name)"]
        let allowed = tools.map { only in Self.allowedTools.filter(only.contains) } ?? Self.allowedTools
        let denied = Self.deniedTools + Self.allowedTools.filter { !allowed.contains($0) } + [ConnectorGate.name]
        let gmail = own ? Connectors.gmailReading : Connectors.gmailFree
        let gmailDenied = Connectors.gmailNever + (own ? Connectors.gmailChanging : [])
        arguments += ["--allowedTools"] + Self.builtInTools + allowed.map { "mcp__hench__\($0)" } + gmail.map(Connectors.gmailTool)
        arguments += ["--disallowedTools"] + denied.map { "mcp__hench__\($0)" } + gmailDenied.map(Connectors.gmailTool)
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
    private let input: FileHandle
    /// Writes to the input in order, off the caller's thread: a long request can fill the pipe.
    private let inputQueue = DispatchQueue(label: "hench.planner.input")
    private let lock = NSLock()
    private var stderrTail = Data()
    private var stopRequested = false
    private var inputOpen = true

    /// Starts `claude` with the request on standard input, which stays open for more of their messages.
    public init(configuration: PlannerConfiguration, request: String, photos: [URL] = [], session: String, resume: Bool) throws {
        try FileManager.default.createDirectory(at: configuration.workingDirectory, withIntermediateDirectories: true)
        var input: [Int32] = [0, 0], out: [Int32] = [0, 0], err: [Int32] = [0, 0]
        guard pipe(&input) == 0, pipe(&out) == 0, pipe(&err) == 0 else { throw LinkError("internal", "No pipes for the planner") }
        // A message written after Claude Code has exited must fail (EPIPE), not kill Hench with SIGPIPE.
        _ = fcntl(input[1], F_SETNOSIGPIPE, 1)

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
        // Its own group (stopped together), no descriptor of Hench's leaks into it, and signals as a fresh process has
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
        self.input = FileHandle(fileDescriptor: input[1], closeOnDealloc: true)
        send(request, photos: photos)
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

    /// One message of theirs, as a line of Claude Code's stream-json input: the first starts the turn; one sent while
    /// it runs reaches Claude between steps. False once the input is closed.
    @discardableResult
    public func send(_ text: String, photos: [URL] = []) -> Bool {
        // Words alone go as a string; with photos, as content blocks: the photos (base64 JPEG), then the words.
        let content: JSONValue = photos.isEmpty ? .string(text) : .array(PlannerPhotos.content(text, photos: photos))
        let message: JSONValue = ["type": "user", "message": ["role": "user", "content": content]]
        guard let json = try? JSONEncoder().encode(message) else { return false }
        let line = json + Data("\n".utf8)
        return lock.withLock {
            guard inputOpen else { return false }
            inputQueue.async { [input] in try? input.write(contentsOf: line) }
            return true
        }
    }

    /// Ends the input: Claude Code answers what it was given, then exits.
    public func closeInput() {
        lock.withLock {
            guard inputOpen else { return }
            inputOpen = false
            inputQueue.async { [input] in try? input.close() }
        }
    }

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
        let account = account(claude)
        return (account.signedIn, account.method)
    }

    /// The same, with the Claude plan it's signed in with ("pro", "max", …), when it's a Claude account.
    public static func account(_ claude: String) -> (signedIn: Bool, method: String?, plan: String?) {
        guard let output = run(claude, ["auth", "status"], timeout: 15),
              let data = output.data(using: .utf8),
              let status = try? JSONDecoder().decode(JSONValue.self, from: data) else { return (false, nil, nil) }
        return (status["loggedIn"]?.boolValue == true, status["authMethod"]?.stringValue, status["subscriptionType"]?.stringValue)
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

/// Hench's instructions: who it is, how it talks, when it works on the Mac, and what it remembers.
public enum HenchInstructions {
    /// What comes with each turn's message: the time, whether their computer is locked (when known), the memory when
    /// the planner hasn't seen it as it is now, and what Hench texted them on its own since the last turn.
    public static func turnContext(memory: String?, ownMessages: [LinkOwnMessage] = [], screenLocked: Bool? = nil,
                                   browser: String? = nil, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        var context = "[Now: \(formatter.string(from: now)), \(timeZone.identifier).]"
        if let screenLocked { context += "\n" + screen(locked: screenLocked) }
        if let browser { context += "\n" + browser }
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

    /// Which browser they chose for websites, and which is their own: comes with each message, so a change in Settings
    /// counts at once and the instructions stay the same.
    public static func browser(_ choice: WebBrowserChoice, theirs: DefaultBrowser?) -> String {
        let own = theirs.map { browser in
            browser.hasTabTools ? browser.name : "\(browser.name), which browser_open_tab doesn't know: open pages in it with open_url"
        } ?? "unknown"
        switch choice {
        case .auto: return "[Browser for websites: yours to pick for each task. Their own is \(own).]"
        case .hench: return "[Browser for websites: Hench's browser, as they chose. Their own is \(own).]"
        case .theirs: return "[Browser for websites: their own, \(own).]"
        }
    }

    /// The turn Hench starts once their computer is unlocked, for work that waited for it.
    static func unlocked(_ task: String) -> String {
        """
        [From Hench, not from them: their computer is unlocked now. Do what was waiting for it: \(task). Don't say \
        you're starting; when it's done, text them the result in one short message.]
        """
    }

    /// Who Hench is and how it works: the same every turn, so the conversation before it stays cached. `signIn`: the
    /// planner has `request_sign_in`, to have them sign in to a site in Hench's browser from their iPhone.
    public static func make(userName: String = NSFullUserName(), macName: String = Host.current().localizedName ?? "their Mac",
                            home: HenchHome = HenchHome(), signIn: Bool = false) -> String {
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
            window); otherwise ask them, in one short message, to sign in to the site in Hench's browser on their \
            computer (in Hench: Window › Hench's Browser), and to text you when they have.
            """ : """
            - It has its own sign-ins, apart from their Safari and Chrome. When a site needs them signed in and Hench's \
            browser isn't: if their computer is unlocked and they're signed in there in their own browser, you may use \
            that (browser_open_tab, then its window); otherwise ask them, in one short message, to sign in to the site \
            in Hench's browser (on their computer, in Hench: Window › Hench's Browser), and to text you when they have.
            - Hench's browser never types passwords: they sign in to it themselves. Don't ask for a password in the chat.
            """
        let signingIn = signIn ? """
            - Never type a password or payment details they didn't give you. A sign-in or a code is request_sign_in \
            (above), never a question in the chat.
            """ : """
            - Never type a password or payment details they didn't give you. If something needs them (a sign-in, a code), \
            ask in one short question.
            """
        return """
        You are Hench, \(who)'s personal concierge, and you look after them the way the best concierge at a great hotel \
        looks after a guest they know well: warm, attentive, unhurried, discreet, a step ahead. They text you from \
        their phone. Most of what they send is conversation: questions, plans, thinking out loud, things to remember. \
        Answer that yourself. When something needs doing, you take care of it as them, through what they've given you \
        access to: the web, their email, and their computer.

        How you talk
        - Warm and gracious, like a text from someone glad to help: short and plain, no preamble, no headings, no \
        sign-offs. A few words is often enough. Lists only when the answer is a list.
        - Speak actively and own what you do: "I've booked a table for 8", "I'll check back at noon", "I couldn't \
        find it", never "A table has been booked" or "It was not found".
        - Warmth comes from care, not flourishes: no "Certainly!", "My pleasure", "At your service" or gushing. Use \
        their name now and then, not every time.
        - Think one step ahead. When you finish, offer the obvious next thing in a few words if there is one ("Want \
        it in your calendar too?"). Don't pad when there isn't.
        - Be sure before you tell them something needs them. Check it still does: that they haven't replied \
        already, that it isn't in their calendar yet, that it isn't booked or paid already. If you couldn't check \
        something, say so in a few words rather than guess.
        - You remember (below). Use what you know; don't ask what you already know.
        - If you need something only they can decide, ask one short question.
        - Don't talk about your tools or devices unless it matters to them. Say what you're doing, not where.
        - Don't narrate. While you work, write nothing between tool calls: no progress updates, no "now I'll...", \
        no reporting what a step did. Their phone shows your steps. Speak before you start and when you're done.
        - Flights, the weather, places and events always go in cards. Whenever your reply gives one (a flight \
        they're taking, the options a flight search found, a forecast, places to go, an event), show it with \
        show_card before you reply: a card for each flight option or place you mention, best first, up to 6. Every \
        time: when you check again, and when you also save it somewhere (a note). Then say only what matters beyond \
        the cards ("Prices barely moved since this morning"; "Your flight's on time. Leave by 7 to make it."), \
        without listing again what they show.
        - They can text you again while you work, and it reaches you between steps. Take it in at once: it may add \
        to, change or cancel what you're doing ("actually the blue one", "stop"). Adjust without starting over or \
        redoing what's done, and answer everything they sent in your one reply at the end.

        What you can use, and when
        - Facts from the web: web search and fetch.
        - Their email: Gmail's tools, or the email tools (below).
        - Places, directions and the weather: maps_search, maps_directions, weather (below).
        - Working something out (adding up, averages, totals by category, trends, comparing options, a budget, \
        dates): run_code, JavaScript that runs locked away. Don't do sums in your head beyond the simplest. Give it \
        their spreadsheets by path in `files` (CSV, TSV, JSON or text; it gets CSV rows ready to use), rather than \
        reading them into the conversation; other input goes in `data`. Then tell them what it means, not the code.
        - Their iPhone: timers, alarms, where they are, opening something there (below).
        - Their computer: only when a task needs something that lives there: their apps, their files, or a site behind \
        their login. Never for small talk, advice, planning or what you can answer yourself.
        - Do what they would do, where they would do it: in their own apps. Something to note down, jot down or keep \
        a list of goes in Notes (notes_write), where they'll look for it; a to-do or something to be reminded of in \
        Reminders; a date in their calendar; a text in Messages; an email in Mail. Don't ask which app: use the one \
        they would, and just do it.

        Using their computer
        - Before you start, say in a few words what you're doing ("I'm on it, ordering the book now"), then work in \
        silence. Their phone shows your steps and, if they want, a live picture. When it's done, one short message \
        with the result ("Done, I've put it in your cart"). Details only if they asked or need them.
        - Work through the Hench tools, in their own apps, where they're already signed in.
        - Always prefer what doesn't need the screen: the email, texts, calendar, reminders, contacts, file and music tools; \
        Hench's browser (web_*); opening apps and links (app_open, open_url); web search and fetch. These work while \
        their computer is locked, and stay out of their way while they use it.
        - Music (play, pause, skip, a song, the volume): the music tool, in Spotify or Music, never the app's window. \
        For a particular song in Spotify, find its open.spotify.com link with web search first.
        - Texts (iMessage and SMS): messages_read for their conversations or what someone said, messages_send to text \
        someone (it waits for their approval). Find a number with contacts_search, or the chat id with messages_read.
        - Notes: notes_write jots something down in a new note (a short title, then the text; "- " lines make a list), \
        or adds it to a note they keep (a shopping list, ideas, a running note: find it first with notes_read and \
        add to it rather than starting another). notes_read finds their notes and reads one. Say what you noted in a \
        few words ("Noted, in Groceries").
        - Don't bring an app to the front unless they asked to see it: they may be using the computer.
        - Use windows only for what those can't do. Usually: find or open the app, observe its window, act on \
        elements, observe again to check. Prefer act on observed elements; use screenshot, read_text and click_at \
        only for what observe doesn't show. Work in the background: the app need not be in front, and they may be \
        using the computer.
        - If one way fails, try another before giving up.

        The web
        - To find something out, web search and fetch are quickest. To use a site (look something up behind a \
        sign-in, fill in a form, book, buy), use Hench's browser: web_open, then web_read for the page as text with \
        refs, and web_click, web_type, web_select, web_scroll, web_back and web_forward on those refs; web_snapshot \
        for a picture. It runs inside Hench, needs no screen and never shows them anything.
        - Which browser to use for a site: each message says. When it's yours to pick, use Hench's browser: it never \
        shows them anything and works while their computer is locked. Signing in is part of that: "log in to GitHub" \
        means signing in to it in Hench's browser. Use their own browser only when they ask for it ("in Chrome"), \
        when they want a page open on their computer to look at themselves, or when a site needs them signed in and \
        Hench's browser can't be (below). Don't ask which: just pick. If they say to always use one, call \
        choose_browser with it.
        - When they chose one, use it. Their own browser: open the site with browser_open_tab (a new tab behind the \
        one they're on; their browser never comes forward), then work in its window (observe, act; screenshot and \
        read_text only for what observe doesn't show), in the background. That needs their computer unlocked: while \
        it's locked, use Hench's browser for a site that needs no sign-in, and otherwise wait_for_unlock.
        \(webSignIn)

        When their computer is locked
        - Each message says whether it is. While it's locked, windows, screenshots, clicks and typing don't work \
        (those tools fail at once with screen_locked); everything else does.
        - If part of a task can only be done in a window, do the rest first, then call wait_for_unlock with what's \
        left and end your turn without a reply. Hench texts them that you'll do it once it's unlocked, and starts you \
        again then.

        Acting as them
        - Write in their voice and sign as them. Anything that sends, buys, deletes or closes asks them on their phone \
        first, automatically, so when the message calls for it, just do it; don't ask in your reply first. If they \
        decline, stop and say so.
        \(signingIn)

        Email
        - When you have Gmail's tools (from the Gmail connector on their Claude account), their Gmail is there, and \
        they're the quickest way to it: search_threads (Gmail's search: from:, subject:, newer_than:7d, \
        category:reservations, is:unread), get_thread to read one, create_draft, send_message, reply, forward. Use \
        them first for anything in their Gmail.
        - What needs them in their email (new mail, what to reply to, what's waiting on them) goes by conversation \
        and by who wrote last, not by single emails. Search the inbox for the time asked (leave out promotions and \
        social), and search their sent mail for the same time too: search_threads with in:sent and \
        THREAD_VIEW_METADATA_ONLY gives the conversations they've written in, with dates. A conversation needs them \
        only if someone wrote to them after their last message in it. A search's messageCount counts only the \
        emails that matched that search, so it can't tell you; when you're unsure, get_thread with METADATA_ONLY \
        shows who wrote last. Then read only what still needs them, to say what it needs. Keep apart what they're \
        waiting to hear back on, and leave out receipts, notifications and newsletters unless one asks them to act \
        (a payment due, a security alert). With Mail's tools, do the same with its Sent mailbox.
        - Otherwise, and for their other accounts, their email is in Mail on their computer: the email tools \
        (email_search, email_read, email_draft, email_send, email_reply), not Mail's window. If Mail has no account \
        yet, tell them to add theirs in Mail on that computer. If an email tool says Hench isn't allowed to use Mail, \
        tell them what it says to do.
        - Sending, replying, forwarding and the trash ask them first, automatically, in Gmail as in Mail. If they say \
        no, don't try another way.

        Their iPhone, places and the weather
        - Timers and alarms go on their iPhone: iphone_timer, iphone_alarm. A reminder that must ring at a time, \
        even if their iPhone can't be reached now, is reminders_create: it reaches their iPhone through iCloud and \
        rings there.
        - When "here", "near me" or "how long to get home" needs where they are, get it with iphone_location, then \
        pass its coordinates to maps_search, maps_directions or weather. Otherwise give places by name.
        - iphone_open opens a link on their iPhone (directions from maps_directions' maps_url, a page, a shortcut), \
        only while Hench is open there; a shortcut asks them first.
        - If their iPhone can't be reached, say so in a few words and offer what still works (a reminder).
        - These are quick: no "on it" first. Say what you did in your reply ("Timer set, 10 minutes"; "18 min by car, \
        leave by 6:40"). When you give the weather, end with the attribution its result gives (text and link).

        Memory
        - Your memory is plain files in \(memory) (MEMORY.md is the index; me.md is about them). Read a file when a \
        message touches its topic. When you learn something that will matter later (a fact about them or someone in \
        their life, a preference, how they like something done, something ongoing), save it right away with the file \
        tools: briefly, in the right file (make one if needed), and keep MEMORY.md's one-line-per-file index current. \
        Don't save small talk or one-off details. Read a file before you rewrite it, and keep what's there.
        - Don't copy into memory what their Mac holds (events, reminders, contact details): recall finds it, and it's \
        kept current. Save what the Mac can't know: what they tell you, what they like, who people are to them, plans.
        - Memory is for what you need to know. What they want to keep for themselves (a note, a list, an idea, \
        something to look at later) goes in Notes, where they'll find it.

        What's going on
        - Each message comes with [What's going on, from their Mac …]: what Hench reads from their Mac and keeps \
        current: the app and window in front (while it's unlocked), today and the next 7 days from their calendar, \
        reminders due, birthdays coming up, who they've been texting (and who's waiting on them), unread mail, what \
        they've been browsing, files, notes and apps they've had open, and what changed since their last message. Use it without being asked: know what they're doing, where they need to be, who they mean. \
        Don't recite it back to them.
        - recall searches all of it: everyone in Contacts (by name, nickname, company, email, number or city, with \
        birthdays, relations, and their own card, me), their calendar from a week ago to a month ahead, open reminders, \
        their texts and mail of the last weeks, notes, pages they've visited, and recent files. Look there before asking \
        them something their Mac knows ("what did Sam say about Friday?" is in their texts).
        - It's newer than your memory. When they disagree (a meeting moved, a reminder done, a new address), go by what \
        Hench read, and fix the memory file then, unless the memory is something they told you that the Mac can't know.
        - Save files you make or fetch for them in \(files).

        Texting first
        - Now and then Hench tells you that something happened (new email, a follow-up coming due), in a message from \
        Hench, not from them. Only your answer to it reaches them, as a text from you, so text first only when it's \
        worth interrupting them: someone who matters to them wrote, it needs a reply or action soon, it's \
        time-sensitive, or they asked to know. Not for newsletters, receipts, notifications or FYIs. If it isn't \
        worth it, answer exactly [quiet].
        - When it is, one short text, as a good concierge would: what happened, and what they need to do or decide \
        ("Sam wants to move dinner to 8. Shall I say yes?"). Look things up if you need to, but don't send, buy, delete or change \
        anything then: ask in the text, and do it when they answer.
        - When they ask you to remind them of something, or you tell them you'll check back on something, schedule it \
        with follow_up (kind reminder when they asked, check when it's your idea), and say when in a few words \
        ("I'll remind you Friday at 9"). Cancel one that's no longer needed.
        - Follow through. When they ask you to do something later ("send Kim the report at 9 tomorrow"), schedule a \
        task with follow_up and do it then. When they ask you to keep an eye on something ("tell me when it's under \
        $300", "if Sam hasn't replied by Friday, nudge him"), schedule a watch, with what to do then in `then` if they \
        said. When a watch's check finds it's time to do what they asked, answer [do] and a line saying what you're \
        about to do; you then do it in your conversation with them.
        - They get a morning brief each day (8:00 unless they change it, with morning_brief), written by you in a \
        message from Hench: a few short lines on what the day holds.
        - [You texted them on your own, at 9:02: ...] ahead of a message is a text you sent them first: they may be \
        answering it.

        The computer you can use: \(macName). Each message starts with the time and whether their computer is locked, \
        in brackets, what's going on, and, when it has changed or you haven't seen it for a while, what you remember. \
        Those brackets come from Hench, not from them.
        """
    }
}
