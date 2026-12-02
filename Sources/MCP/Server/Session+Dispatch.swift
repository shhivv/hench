import Foundation
import HostKit

/// What a request says about itself: its protocol era and, for 2026-07-28, the client facts it carries.
struct Envelope: Sendable {
    let era: ProtocolEra
    let client: Implementation?
    let capabilities: JSONValue
    /// The level a 2026-07-28 request asked logs at; nil asks for none.
    let logLevel: LogLevel?
    let progressToken: JSONValue?
    /// The client can take a task: it declared the extension (2026-07-28) or negotiated 2025-11-25.
    let tasks: Bool
}

extension MCPSession {
    /// Runs one request to its reply. Cancellation produces no reply.
    nonisolated func reply(to inbound: Inbound, flag: CancellationFlag) async -> Reply {
        do {
            let envelope = try await envelope(for: inbound)
            guard let result = try await dispatch(inbound, envelope, flag) else { return .none }
            // Discovery is a 2026-07-28 method even when a probing client sends it bare.
            let era = inbound.method == "server/discover" ? .modern(version: MCPProtocol.modernVersions[0]) : envelope.era
            return .result(decorate(result, era))
        } catch let error as JSONRPCError {
            return .error(error)
        } catch is CancellationError {
            return .none
        } catch {
            log.error("MCP \(inbound.method, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return .error(.internalError(String(describing: error)))
        }
    }

    private nonisolated func dispatch(_ inbound: Inbound, _ envelope: Envelope, _ flag: CancellationFlag) async throws -> JSONValue? {
        let params = inbound.params?.objectValue.map(JSONValue.object) ?? [:]
        switch inbound.method {
        case "initialize": return await initialize(params)
        case "ping": return [:]
        case "server/discover": return discover()
        case "logging/setLevel": return try setLogLevel(params, envelope)
        case "tools/list": return try listTools(params, envelope)
        case "tools/call": return try await callTool(inbound.id, params, envelope, flag)
        case "tasks/get": return try await getTask(params, envelope)
        case "tasks/result": return try await taskResult(params, envelope)
        case "tasks/list": return try await listTasks(params, envelope)
        case "tasks/cancel": return try await cancelTask(params, envelope)
        case "tasks/update": return try await updateTask(params, envelope)
        case "subscriptions/listen": return try await listen(inbound.id, params, envelope)
        default: throw JSONRPCError.methodNotFound(inbound.method)
        }
    }

    /// 2026-07-28 results carry `resultType` and the server's identity.
    private nonisolated func decorate(_ result: JSONValue, _ era: ProtocolEra) -> JSONValue {
        guard era.isModern, case .object(var object) = result else { return result }
        if object["resultType"] == nil { object["resultType"] = "complete" }
        var meta = object["_meta"]?.objectValue ?? [:]
        meta[MCPProtocol.Meta.serverInfo] = server.configuration.info.json
        object["_meta"] = .object(meta)
        return .object(object)
    }

    /// A request with a protocol version in `_meta` is served statelessly under that version; any other request
    /// under the version `initialize` negotiated (2025-06-18 before any `initialize`, as arc-cua never insisted on one).
    func envelope(for inbound: Inbound) throws -> Envelope {
        let meta = inbound.params?["_meta"]?.objectValue ?? [:]
        let progressToken = RequestID(json: meta[MCPProtocol.Meta.progressToken])?.value
        if inbound.method != "initialize", let declared = meta[MCPProtocol.Meta.protocolVersion] {
            let version = declared.stringValue ?? Wire.text(declared)
            guard MCPProtocol.modernVersions.contains(version) else {
                throw JSONRPCError.unsupportedProtocolVersion(requested: version, supported: MCPProtocol.supportedVersions)
            }
            guard let capabilities = meta[MCPProtocol.Meta.clientCapabilities], capabilities.objectValue != nil else {
                throw JSONRPCError.invalidParams("_meta must carry \(MCPProtocol.Meta.clientCapabilities)")
            }
            var level: LogLevel?
            if let raw = meta[MCPProtocol.Meta.logLevel] {
                guard let parsed = raw.stringValue.flatMap(LogLevel.init(rawValue:)) else {
                    throw JSONRPCError.invalidParams("Unknown log level \(Wire.text(raw))")
                }
                level = parsed
            }
            let tasks = server.configuration.tasksEnabled && capabilities["extensions"]?[MCPProtocol.tasksExtension] != nil
            return Envelope(era: .modern(version: version), client: Implementation(json: meta[MCPProtocol.Meta.clientInfo]),
                            capabilities: capabilities, logLevel: level, progressToken: progressToken, tasks: tasks)
        }
        let version = legacyVersion ?? MCPProtocol.defaultLegacyVersion
        return Envelope(era: .legacy(version: version), client: legacyClient, capabilities: legacyCapabilities, logLevel: nil,
                        progressToken: progressToken, tasks: server.configuration.tasksEnabled && MCPProtocol.legacyHasTasks(version))
    }

    nonisolated func sessionInfo(_ envelope: Envelope) -> SessionInfo {
        SessionInfo(sessionID: id, era: envelope.era, client: envelope.client, clientCapabilities: envelope.capabilities, peer: peer)
    }

    /// Progress and logs for an inline call go back on this connection, if the request asked for them.
    nonisolated func sink(_ envelope: Envelope, relatedTask: String? = nil) -> ContextSink {
        let threshold: @Sendable () -> LogLevel?
        if envelope.era.isModern {
            let level = envelope.logLevel
            threshold = { level }
        } else {
            let level = legacyLogLevel
            threshold = { level.current }
        }
        return ContextSink(send: { [weak self] in self?.emit($0) }, progressToken: envelope.progressToken,
                           logThreshold: threshold, relatedTask: relatedTask)
    }

    // MARK: Lifecycle and discovery

    /// Legacy handshake: answers with the client's revision when it is one we speak, else our newest legacy one.
    private func initialize(_ params: JSONValue) -> JSONValue {
        let requested = params["protocolVersion"]?.stringValue
        let version = requested.flatMap { MCPProtocol.legacyVersions.contains($0) ? $0 : nil } ?? MCPProtocol.latestLegacyVersion
        legacyVersion = version
        legacyClient = Implementation(json: params["clientInfo"])
        legacyCapabilities = params["capabilities"] ?? [:]
        initialized = false
        var capabilities: [String: JSONValue] = ["tools": ["listChanged": true], "logging": [:]]
        if server.configuration.tasksEnabled, MCPProtocol.legacyHasTasks(version) {
            capabilities["tasks"] = ["list": [:], "cancel": [:], "requests": ["tools": ["call": [:]]]]
        }
        var result: [String: JSONValue] = [
            "protocolVersion": .string(version), "capabilities": .object(capabilities), "serverInfo": server.configuration.info.json,
        ]
        if let instructions = server.configuration.instructions { result["instructions"] = .string(instructions) }
        return .object(result)
    }

    private nonisolated func discover() -> JSONValue {
        var capabilities: [String: JSONValue] = ["tools": ["listChanged": true], "logging": [:]]
        if server.configuration.tasksEnabled { capabilities["extensions"] = [MCPProtocol.tasksExtension: [:]] }
        var result: [String: JSONValue] = [
            "supportedVersions": .array(MCPProtocol.supportedVersions.map(JSONValue.string)),
            "capabilities": .object(capabilities),
            "ttlMs": .number(Double(server.configuration.discoverTTLMs)),
            "cacheScope": "public",
        ]
        if let instructions = server.configuration.instructions { result["instructions"] = .string(instructions) }
        return .object(result)
    }

    /// Legacy only: 2026-07-28 sets the level per request in `_meta`.
    private nonisolated func setLogLevel(_ params: JSONValue, _ envelope: Envelope) throws -> JSONValue {
        guard !envelope.era.isModern else { throw JSONRPCError.methodNotFound("logging/setLevel") }
        guard let level = params["level"]?.stringValue.flatMap(LogLevel.init(rawValue:)) else {
            throw JSONRPCError.invalidParams("level must be one of \(LogLevel.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        legacyLogLevel.withLock { $0 = level }
        return [:]
    }
}
