import Foundation
import HostKit
import MCP

// Hench's own agent loop on the Claude Messages API: what the shipping app thinks with, where the person has no
// Claude Code. Each turn streams one or more requests: Claude's words and progress updates stream to the phone, its
// calls to Hench's tools run on this Mac (through the host's own MCP socket, as Claude Code's would), and web search
// and fetch run on Anthropic's side. The conversation is kept on the Mac, one file per planner session, and only
// ever appended to, so the prompt cache and Claude's earlier thinking stay valid from turn to turn.

/// Where Hench reaches Claude, and how it signs its requests.
public struct ClaudeAPIEndpoint: Sendable {
    public var url: URL
    /// The headers that authenticate a request, read for each request (a key or token can change); nil when Hench
    /// has none.
    public var credentials: @Sendable () -> [String: String]?
    /// Why there are no credentials, in a sentence the user can act on.
    public var missingCredentials: String

    public init(url: URL, missingCredentials: String, credentials: @escaping @Sendable () -> [String: String]?) {
        self.url = url; self.credentials = credentials; self.missingCredentials = missingCredentials
    }

    /// The Claude API itself, with an Anthropic API key.
    public static func anthropic(apiKey: @escaping @Sendable () -> String?) -> ClaudeAPIEndpoint {
        ClaudeAPIEndpoint(url: URL(string: "https://api.anthropic.com/v1/messages")!,
                          missingCredentials: "Add a Claude API key in Hench on your computer so it can think.") {
            guard let key = apiKey(), !key.isEmpty else { return nil }
            return ["x-api-key": key]
        }
    }
}

/// Hench's tools for one turn.
public protocol PlannerTools: Sendable {
    func open() async throws -> PlannerToolbox
}

/// The tools of one turn: their definitions in the Messages API's form, and a way to run them.
public protocol PlannerToolbox: AnyObject, Sendable {
    var definitions: [JSONValue] { get }
    func call(_ name: String, input: JSONValue) async -> PlannerToolResult
    /// Ends the turn's use of the tools; a call still running fails.
    func close() async
}

public struct PlannerToolResult: Sendable, Equatable {
    /// The tool_result's content: text and image blocks.
    public var content: [JSONValue]
    public var isError: Bool

    public init(content: [JSONValue], isError: Bool) {
        self.content = content; self.isError = isError
    }

    public static func text(_ text: String, isError: Bool = false) -> PlannerToolResult {
        PlannerToolResult(content: [["type": "text", "text": .string(text)]], isError: isError)
    }

    /// The text of it, for the phone's step.
    public var text: String {
        content.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }.joined(separator: "\n")
    }
}

/// The running Hench's tools, through its MCP socket: the same tools, sessions and approvals Claude Code gets.
public struct HostSocketTools: PlannerTools {
    public let socketPath: String
    public let allowed: Set<String>

    public init(socketPath: String = UnixSocketServer.defaultPath, allowed: [String] = PlannerConfiguration.allowedTools) {
        self.socketPath = socketPath; self.allowed = Set(allowed)
    }

    public func open() async throws -> PlannerToolbox {
        let client = try MCPClient.connect(socketPath: socketPath, clientInfo: Implementation(name: "hench-planner", version: "1"))
        do {
            try await client.initialize()
            let tools = try await client.listTools()
            let definitions = tools.compactMap { tool -> JSONValue? in
                guard let name = tool["name"]?.stringValue, allowed.contains(name) else { return nil }
                var definition: [String: JSONValue] = ["name": .string(name), "input_schema": tool["inputSchema"] ?? ["type": "object"]]
                if let description = tool["description"]?.stringValue { definition["description"] = .string(description) }
                return .object(definition)
            }
            return MCPToolbox(client: client, definitions: definitions, allowed: allowed)
        } catch {
            await client.close()
            throw error
        }
    }
}

final class MCPToolbox: PlannerToolbox, @unchecked Sendable {
    let client: MCPClient
    let definitions: [JSONValue]
    let allowed: Set<String>

    init(client: MCPClient, definitions: [JSONValue], allowed: Set<String>) {
        self.client = client; self.definitions = definitions; self.allowed = allowed
    }

    func call(_ name: String, input: JSONValue) async -> PlannerToolResult {
        guard allowed.contains(name) else { return .text("Hench has no tool named \(name).", isError: true) }
        do {
            let result = try await client.callTool(name, arguments: input.objectValue ?? [:])
            var content: [JSONValue] = []
            for item in result["content"]?.arrayValue ?? [] {
                switch item["type"]?.stringValue {
                case "text":
                    if let text = item["text"]?.stringValue { content.append(["type": "text", "text": .string(text)]) }
                case "image":
                    if let data = item["data"]?.stringValue, let type = item["mimeType"]?.stringValue {
                        content.append(["type": "image", "source": ["type": "base64", "media_type": .string(type), "data": .string(data)]])
                    }
                default:
                    break
                }
            }
            if content.isEmpty, let structured = result["structuredContent"],
               let data = try? JSONEncoder().encode(structured), let text = String(data: data, encoding: .utf8) {
                content.append(["type": "text", "text": .string(text)])
            }
            if content.isEmpty { content.append(["type": "text", "text": "(no output)"]) }
            return PlannerToolResult(content: content, isError: result["isError"]?.boolValue ?? false)
        } catch MCPClient.Failure.rpc(let error) {
            return .text(error.message, isError: true)
        } catch {
            return .text("The tool didn't finish: \(error)", isError: true)
        }
    }

    func close() async { await client.close() }
}

/// Thinks with Claude on the Messages API.
public final class ClaudeAPIHarness: PlannerHarness, @unchecked Sendable {
    public static let apiVersion = "2026-10-21"
    /// Progress updates between tool calls, as text (Claude Opus 5.5 writes them as thinking blocks).
    public static let betas = ["thinking-display-updates-2026-08-18"]

    let endpoint: ClaudeAPIEndpoint
    let model: String
    let effort: String
    let maxTokens: Int
    let tools: PlannerTools
    let sessions: URL
    let urlSession: URLSession
    /// When a conversation's last request read more than this many tokens, it is summarized before the next turn.
    let compactAt: Int
    /// The longest a retry waits.
    let maxBackoff: TimeInterval

    public init(endpoint: ClaudeAPIEndpoint, model: String = "claude-opus-5-5", effort: String = "medium", maxTokens: Int = 32000,
                tools: PlannerTools = HostSocketTools(), directory: URL, urlSession: URLSession? = nil, compactAt: Int = 160_000,
                maxBackoff: TimeInterval = 20) {
        self.endpoint = endpoint; self.model = model; self.effort = effort; self.maxTokens = maxTokens; self.tools = tools
        self.compactAt = compactAt; self.maxBackoff = maxBackoff
        sessions = directory.appendingPathComponent("sessions", isDirectory: true)
        self.urlSession = urlSession ?? {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 300
            configuration.timeoutIntervalForResource = 3600
            return URLSession(configuration: configuration)
        }()
    }

    public func check() async -> LinkPlannerStatus {
        let ready = endpoint.credentials() != nil
        return LinkPlannerStatus(kind: "claude_api", available: ready, signedIn: ready, model: model,
                                 detail: ready ? nil : endpoint.missingCredentials)
    }

    public func start(_ request: String, instructions: String, session: String, resume: Bool, tools: [String]?) throws -> PlannerRun {
        try start(request, photos: [], instructions: instructions, session: session, resume: resume, tools: tools)
    }

    public func start(_ request: String, photos: [URL], instructions: String, session: String, resume: Bool, tools: [String]?) throws -> PlannerRun {
        guard endpoint.credentials() != nil else { throw LinkError("planner_unavailable", endpoint.missingCredentials) }
        let run = ClaudeAPIRun(harness: self, request: request, photos: photos, instructions: instructions, session: session,
                               resume: resume, only: tools.map(Set.init))
        run.begin()
        return run
    }

    // MARK: Sessions

    struct Session: Codable {
        var messages: [JSONValue] = []
        /// How many tokens the last request read: what the next one starts from.
        var lastInputTokens = 0
    }

    func sessionURL(_ id: String) -> URL {
        let safe = id.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return sessions.appendingPathComponent("\(safe.isEmpty ? "session" : safe).json")
    }

    func load(_ id: String) -> Session {
        guard let data = try? Data(contentsOf: sessionURL(id)), let session = try? JSONDecoder().decode(Session.self, from: data) else {
            return Session()
        }
        return session
    }

    func save(_ session: Session, _ id: String) {
        try? FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(session) else { return }
        try? data.write(to: sessionURL(id), options: [.atomic])
    }

    // MARK: Requests

    func body(instructions: String, tools: [JSONValue], messages: [JSONValue]) -> JSONValue {
        [
            "model": .string(model),
            "max_tokens": .number(Double(maxTokens)),
            "stream": true,
            "system": [["type": "text", "text": .string(instructions)]],
            "tools": .array(tools + [
                ["type": "web_search_20260209", "name": "web_search"],
                ["type": "web_fetch_20260209", "name": "web_fetch"],
            ]),
            "thinking": ["type": "adaptive", "display": "updates"],
            "output_config": ["effort": .string(effort)],
            // Each request caches the conversation so far, for the next.
            "cache_control": ["type": "ephemeral"],
            "messages": .array(messages),
        ]
    }

    func urlRequest(_ body: JSONValue) throws -> URLRequest {
        guard let credentials = endpoint.credentials() else { throw APIFailure(status: 401, type: "authentication_error", message: endpoint.missingCredentials) }
        var request = URLRequest(url: endpoint.url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue(Self.betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")
        for (name, value) in credentials { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    /// Why a request failed.
    struct APIFailure: Error, Equatable {
        var status: Int?
        var type: String
        var message: String
        var retryAfter: TimeInterval?

        var retryable: Bool {
            if let status { return [408, 429, 500, 502, 503, 504, 529].contains(status) }
            return ["overloaded_error", "api_error", "rate_limit_error", "network"].contains(type)
        }

        /// Claude's earlier thinking no longer matches the conversation (its instructions or tools changed).
        var thinkingMismatch: Bool {
            status == 400 && message.lowercased().contains("thinking")
        }

        /// For the person, in a sentence.
        var explanation: String {
            switch (status, type) {
            case (401, _), (_, "authentication_error"): return "Claude didn't accept Hench's key. Check it in Hench on your computer."
            case (403, _), (_, "permission_error"): return "Hench's Claude account isn't allowed to do that."
            case (429, _), (_, "rate_limit_error"): return "Claude is getting too many requests from Hench right now. Try again in a minute."
            case (529, _), (_, "overloaded_error"): return "Claude is overloaded right now. Try again shortly."
            case (_, "network"): return "Hench couldn't reach Claude: \(message)"
            case (400, _): return "Claude couldn't take that request: \(message)"
            default: return "Claude had a problem (\(status.map(String.init) ?? type)): \(message)"
            }
        }
    }
}

/// One turn on the Messages API.
final class ClaudeAPIRun: PlannerRun, @unchecked Sendable {
    let updates: AsyncStream<PlannerUpdate>
    private let continuation: AsyncStream<PlannerUpdate>.Continuation
    private let harness: ClaudeAPIHarness
    private let request: String
    private let instructions: String
    private let sessionID: String
    private let resume: Bool
    /// Only these of Hench's tools, when given.
    private let only: Set<String>?
    private let lock = NSLock()
    private var stopped = false
    private var failure: String?
    private var work: Task<Void, Never>?
    private var toolbox: PlannerToolbox?
    private let done = DispatchGroup()
    /// Messages they sent while the turn runs (content blocks: photos, then words), for Claude's next round; nil once
    /// the turn has ended.
    private var steering: [JSONValue]? = []
    /// The photos with the request.
    private let photos: [URL]

    /// The most rounds (requests) a turn may take.
    static let maxRounds = 80
    static let interrupted = "This part of the response was interrupted before it finished."
    static let compactionPrompt = """
    [From Hench, not from them: this conversation has grown long, so it is about to be replaced by your summary of it. \
    Write that summary now, as notes to yourself: who you are talking with and about what; what you did and found; \
    what was decided; what is still open, waiting, or promised; and anything they told you that matters and isn't in \
    your memory files yet (save it there first if it should outlast this conversation). Keep exact names, dates, \
    numbers, links and file paths. Answer with the summary only, in plain text.]
    """

    init(harness: ClaudeAPIHarness, request: String, photos: [URL] = [], instructions: String, session: String, resume: Bool,
         only: Set<String>? = nil) {
        self.harness = harness; self.request = request; self.photos = photos; self.instructions = instructions; sessionID = session
        self.resume = resume
        self.only = only
        (updates, continuation) = AsyncStream<PlannerUpdate>.makeStream()
    }

    var wasStopped: Bool { lock.withLock { stopped } }

    func begin() {
        done.enter()
        work = Task { [self] in
            let failure = await turn()
            lock.withLock { self.failure = failure }
            continuation.yield(.finished(result: nil, error: failure))
            continuation.finish()
            done.leave()
        }
    }

    func steer(_ text: String) -> Bool {
        steer(text, photos: [])
    }

    func steer(_ text: String, photos: [URL]) -> Bool {
        let blocks = PlannerPhotos.content(text, photos: photos)
        return lock.withLock {
            guard !stopped, steering != nil else { return false }
            steering?.append(contentsOf: blocks)
            return true
        }
    }

    /// What they sent since the last round, as content blocks; with nothing waiting and `ending`, the turn stops taking
    /// messages (atomically, so none is accepted and then lost).
    private func takeSteering(ending: Bool) -> [JSONValue] {
        lock.withLock {
            let blocks = steering ?? []
            steering = blocks.isEmpty && ending ? nil : []
            return blocks
        }
    }

    func stop() {
        let toolbox = lock.withLock { () -> PlannerToolbox? in
            stopped = true
            return self.toolbox
        }
        work?.cancel()
        if let toolbox { Task { await toolbox.close() } }
    }

    func ended() async -> String? {
        await withCheckedContinuation { continuation in
            done.notify(queue: .global()) { continuation.resume(returning: self.lock.withLock { self.failure }) }
        }
    }

    // MARK: The turn

    /// Runs the turn; nil when it ended normally (or was stopped), else why it failed.
    private func turn() async -> String? {
        var session = resume ? harness.load(sessionID) : ClaudeAPIHarness.Session()

        let box: PlannerToolbox?
        do {
            box = try await harness.tools.open()
        } catch {
            box = nil
        }
        lock.withLock { toolbox = box }
        defer { if let box { Task { await box.close() } } }
        continuation.yield(.started(henchConnected: box != nil))
        let only = self.only
        let definitions = (box?.definitions ?? []).filter { only?.contains($0["name"]?.stringValue ?? "") ?? true }

        // A long conversation is replaced by Claude's own summary of it, before this turn.
        var opening: [JSONValue] = []
        if session.lastInputTokens > harness.compactAt, !session.messages.isEmpty {
            if let summary = await summarize(session.messages, tools: definitions) {
                session = ClaudeAPIHarness.Session()
                opening.append(["type": "text", "text": .string("[Your summary of the conversation so far, from before it was shortened:\n\(summary)]")])
            }
        }
        opening.append(contentsOf: PlannerPhotos.content(request, photos: photos))
        Self.appendUser(&session.messages, opening)
        let before = session

        var pauses = 0
        var strippedThinking = false
        for _ in 0..<Self.maxRounds {
            if wasStopped { break }
            let response: Streamed
            do {
                response = try await stream(harness.body(instructions: instructions, tools: definitions, messages: session.messages), show: true)
            } catch let failure as ClaudeAPIHarness.APIFailure where failure.thinkingMismatch && !strippedThinking {
                // The instructions or tools changed since Claude's earlier thinking: go on without that thinking.
                strippedThinking = true
                session.messages = Self.withoutThinking(session.messages)
                continue
            } catch {
                harness.save(session, sessionID)
                if wasStopped || error is CancellationError { return nil }
                return (error as? ClaudeAPIHarness.APIFailure)?.explanation ?? "Hench couldn't reach Claude: \(error.localizedDescription)"
            }
            session.lastInputTokens = response.inputTokens
            if response.stopReason == "refusal" {
                // Leave the turn out of the conversation, so the next one isn't refused for it too.
                harness.save(ClaudeAPIHarness.Session(messages: Array(before.messages.dropLast()), lastInputTokens: before.lastInputTokens), sessionID)
                return "Claude declined to answer that."
            }
            if !response.content.isEmpty { session.messages.append(["role": "assistant", "content": .array(response.content)]) }

            let calls = response.content.filter { $0["type"]?.stringValue == "tool_use" }
            if !calls.isEmpty {
                var results: [JSONValue] = []
                for call in calls {
                    let id = call["id"]?.stringValue ?? ""
                    let result: PlannerToolResult
                    if wasStopped {
                        result = .text("Stopped by the user before this ran.", isError: true)
                    } else if response.stopReason == "max_tokens" {
                        result = .text("This call was cut off before its input was complete, so it didn't run. Try again with a shorter input.", isError: true)
                    } else if let raw = response.invalidInputs[id] {
                        result = .text(Self.json(["INVALID_JSON": .string(raw)]), isError: true)
                    } else if let only, !only.contains(call["name"]?.stringValue ?? "") {
                        result = .text("Hench has no tool named \(call["name"]?.stringValue ?? "") in this conversation.", isError: true)
                    } else if let box {
                        result = await box.call(call["name"]?.stringValue ?? "", input: call["input"] ?? [:])
                    } else {
                        result = .text("Hench's tools aren't running on the Mac right now.", isError: true)
                    }
                    continuation.yield(.toolFinished(id: id, output: result.text, isError: result.isError))
                    var block: [String: JSONValue] = ["type": "tool_result", "tool_use_id": .string(id), "content": .array(result.content)]
                    if result.isError { block["is_error"] = true }
                    results.append(.object(block))
                }
                // Anything they texted meanwhile goes with the results, so Claude takes it in before its next step.
                Self.appendUser(&session.messages, results + takeSteering(ending: false))
                harness.save(session, sessionID)
                continue
            }
            harness.save(session, sessionID)
            if response.stopReason == "pause_turn" {
                // Web search paused a long server-side turn: send it back as it is, and it carries on.
                pauses += 1
                if pauses <= 5 { continue }
            }
            // A message that came as Claude answered gets one more round, rather than waiting for the next turn.
            let late = takeSteering(ending: true)
            if late.isEmpty { break }
            Self.appendUser(&session.messages, late)
        }
        _ = takeSteering(ending: true)
        harness.save(session, sessionID)
        return nil
    }

    /// Claude's summary of the conversation, or nil if it couldn't write one. Sent as one more turn of the same
    /// conversation (same instructions and tools), so it reads the conversation from the cache.
    private func summarize(_ messages: [JSONValue], tools: [JSONValue]) async -> String? {
        var messages = messages
        Self.appendUser(&messages, [["type": "text", "text": .string(Self.compactionPrompt)]])
        guard let response = try? await stream(harness.body(instructions: instructions, tools: tools, messages: messages), show: false)
        else { return nil }
        let text = response.content.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }.joined(separator: "\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    // MARK: Streaming

    struct Streamed {
        var content: [JSONValue] = []
        var stopReason: String?
        var inputTokens = 0
        /// Tool calls whose input wasn't valid JSON: their raw input, by call id.
        var invalidInputs: [String: String] = [:]
    }

    /// Sends one request and reads its stream, retrying failures that happen before anything was shown.
    private func stream(_ body: JSONValue, show: Bool) async throws -> Streamed {
        var attempt = 0
        while true {
            attempt += 1
            var shown = false
            do {
                return try await streamOnce(body, show: show, shown: &shown)
            } catch let failure as ClaudeAPIHarness.APIFailure where failure.retryable && !shown && attempt < 4 && !wasStopped {
                let wait = min(failure.retryAfter ?? pow(2, Double(attempt - 1)), harness.maxBackoff)
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    private func streamOnce(_ body: JSONValue, show: Bool, shown: inout Bool) async throws -> Streamed {
        let request = try harness.urlRequest(body)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await harness.urlSession.bytes(for: request)
        } catch let error as URLError where error.code != .cancelled {
            throw ClaudeAPIHarness.APIFailure(status: nil, type: "network", message: error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            let parsed = try? JSONDecoder().decode(JSONValue.self, from: data)
            let retryAfter = ((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after")).flatMap(TimeInterval.init)
            throw ClaudeAPIHarness.APIFailure(status: status, type: parsed?["error"]?["type"]?.stringValue ?? "http_error",
                                              message: parsed?["error"]?["message"]?.stringValue ?? String(decoding: data.prefix(300), as: UTF8.self),
                                              retryAfter: retryAfter)
        }

        var result = Streamed()
        var messageID = "message"
        var blocks: [Int: [String: JSONValue]] = [:]
        var partialInput: [Int: String] = [:]
        var startedText: Set<Int> = []
        do {
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                guard let event = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)) else { continue }
                let index = event["index"]?.intValue ?? 0
                let blockID = "\(messageID)-\(index)"
                switch event["type"]?.stringValue {
                case "message_start":
                    messageID = event["message"]?["id"]?.stringValue ?? messageID
                    let usage = event["message"]?["usage"]
                    result.inputTokens = (usage?["input_tokens"]?.intValue ?? 0) + (usage?["cache_creation_input_tokens"]?.intValue ?? 0)
                        + (usage?["cache_read_input_tokens"]?.intValue ?? 0)
                case "content_block_start":
                    guard let block = event["content_block"]?.objectValue else { continue }
                    blocks[index] = block
                    let type = block["type"]?.stringValue ?? ""
                    if type == "tool_use" || type == "server_tool_use" { partialInput[index] = "" }
                    if show, type.hasSuffix("_tool_result"), let id = block["tool_use_id"]?.stringValue {
                        let failed = block["content"]?["type"]?.stringValue?.hasSuffix("_error") ?? false
                        continuation.yield(.toolFinished(id: id, output: failed ? "failed" : "", isError: failed))
                        shown = true
                    }
                case "content_block_delta":
                    guard var block = blocks[index], let delta = event["delta"] else { continue }
                    switch delta["type"]?.stringValue {
                    case "text_delta":
                        let text = delta["text"]?.stringValue ?? ""
                        block["text"] = .string((block["text"]?.stringValue ?? "") + text)
                        if show, !text.isEmpty {
                            if startedText.insert(index).inserted { continuation.yield(.textStarted(id: blockID)) }
                            continuation.yield(.textDelta(id: blockID, text: text))
                            shown = true
                        }
                    case "thinking_delta":
                        // Under display "updates", thinking with text is a progress update, written for the person.
                        let text = delta["thinking"]?.stringValue ?? ""
                        block["thinking"] = .string((block["thinking"]?.stringValue ?? "") + text)
                        if show, !text.isEmpty {
                            if startedText.insert(index).inserted { continuation.yield(.textStarted(id: blockID)) }
                            continuation.yield(.textDelta(id: blockID, text: text))
                            shown = true
                        }
                    case "signature_delta":
                        block["signature"] = delta["signature"]
                    case "input_json_delta":
                        partialInput[index, default: ""] += delta["partial_json"]?.stringValue ?? ""
                    case "citations_delta":
                        if let citation = delta["citation"] { block["citations"] = .array((block["citations"]?.arrayValue ?? []) + [citation]) }
                    default:
                        break
                    }
                    blocks[index] = block
                case "content_block_stop":
                    guard var block = blocks[index] else { continue }
                    let type = block["type"]?.stringValue ?? ""
                    if let raw = partialInput[index] {
                        if raw.isEmpty {
                            block["input"] = [:]
                        } else if let input = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)), input.objectValue != nil {
                            block["input"] = input
                        } else {
                            block["input"] = [:]
                            if let id = block["id"]?.stringValue { result.invalidInputs[id] = raw }
                        }
                        blocks[index] = block
                        if show, let id = block["id"]?.stringValue, let name = block["name"]?.stringValue {
                            continuation.yield(.toolStarted(id: id, name: name, input: block["input"] ?? [:]))
                            shown = true
                        }
                    } else if show, startedText.contains(index) {
                        let text = (type == "thinking" ? block["thinking"] : block["text"])?.stringValue ?? ""
                        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.yield(.textEnded(id: blockID, text: words == Self.interrupted ? "" : text))
                    }
                case "message_delta":
                    if let reason = event["delta"]?["stop_reason"]?.stringValue { result.stopReason = reason }
                case "error":
                    throw ClaudeAPIHarness.APIFailure(status: nil, type: event["error"]?["type"]?.stringValue ?? "api_error",
                                                      message: event["error"]?["message"]?.stringValue ?? "The stream failed.")
                default:
                    break
                }
            }
        } catch let error as URLError where error.code != .cancelled {
            throw ClaudeAPIHarness.APIFailure(status: nil, type: "network", message: error.localizedDescription)
        }
        guard result.stopReason != nil else {
            throw ClaudeAPIHarness.APIFailure(status: nil, type: "network", message: "The answer stopped coming before it was complete.")
        }
        result.content = blocks.keys.sorted().compactMap { blocks[$0].map(JSONValue.object) }
        return result
    }

    // MARK: Helpers

    /// Adds content as the user's, joining it to the last message when that is the user's too (a turn that stopped
    /// before Claude answered).
    static func appendUser(_ messages: inout [JSONValue], _ content: [JSONValue]) {
        if let last = messages.last, last["role"]?.stringValue == "user" {
            let earlier: [JSONValue] = last["content"]?.arrayValue ?? last["content"]?.stringValue.map { [["type": "text", "text": .string($0)]] } ?? []
            messages[messages.count - 1] = ["role": "user", "content": .array(earlier + content)]
        } else {
            messages.append(["role": "user", "content": .array(content)])
        }
    }

    /// The conversation without Claude's thinking blocks (an assistant message left empty is dropped).
    static func withoutThinking(_ messages: [JSONValue]) -> [JSONValue] {
        messages.compactMap { message in
            guard message["role"]?.stringValue == "assistant", let content = message["content"]?.arrayValue else { return message }
            let kept = content.filter { !["thinking", "redacted_thinking"].contains($0["type"]?.stringValue ?? "") }
            return kept.isEmpty ? nil : ["role": "assistant", "content": .array(kept)]
        }
    }

    static func json(_ value: JSONValue) -> String {
        (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
