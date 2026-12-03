import Foundation
import HostEngine
import HostKit
import MCP

/// Engine operations as MCP tools. Direct calls run in the caller's session (its ledger, its allowed risks)
/// and are audited like task actions.
enum OperationTools {
    /// Read-only tools that may answer while another call drives the Mac.
    static let concurrentReads: Set<String> = ["status", "apps", "windows", "commands", "list_tasks", "get_task"]

    /// What every tool that needs the screen says about it, so a planner picks a route that doesn't when one exists.
    static let screenNote = " Needs the screen: while it's locked this fails at once with screen_locked. When a tool that doesn't need the screen can do the job (email, files, calendars, reminders, contacts, browser tabs, an app's scripting commands), use that instead: it works while the screen is locked and doesn't disturb the person at the computer."

    static func register(_ operations: [HostOperation], on hostServer: AeroServer, remote: Bool) {
        for operation in operations {
            let spec = operation.spec
            if remote, spec.opClass == .rawInput, !hostServer.host.config.rawInputToolsEnabled.remote { continue }
            let tool = MCPTool(
                name: spec.name, title: spec.title, description: spec.needsScreen ? spec.description + screenNote : spec.description,
                inputSchema: spec.inputSchema,
                annotations: MCPTool.Annotations(title: spec.title, readOnlyHint: spec.readOnly, destructiveHint: spec.destructive,
                                                 idempotentHint: spec.idempotent, openWorldHint: spec.openWorld),
                concurrent: spec.readOnly && concurrentReads.contains(spec.name)
            )
            hostServer.server.registry.register(tool) { [weak hostServer] arguments, request in
                guard let hostServer else { throw HostError(.internalError, "The host is shutting down") }
                return try await call(operation, arguments: arguments, request: request, hostServer: hostServer, remote: remote)
            }
        }
    }

    static func call(_ operation: HostOperation, arguments: Arguments, request: RequestContext, hostServer: AeroServer, remote: Bool) async throws -> ToolOutput {
        let host = hostServer.host
        let session = request.session.sessionID
        let caller = hostServer.caller(request, remote: remote)
        let context = host.context(caller: caller, session: session, allowedRisks: hostServer.sessions.allowedRisks(session),
                                   asksForRisks: hostServer.asksForRisks, approvalTimeout: hostServer.approvalTimeout,
                                   cancelled: { request.isCancelled })
        let started = HostClock.nowMs()
        do {
            try operation.checkScreen(host.screen)
            let result = try await operation.handler(arguments, context)
            if !operation.spec.readOnly {
                audit(host, caller: caller, op: operation.spec.name, status: result.status, channel: result.channel, error: nil,
                      elapsedMs: HostClock.elapsedMs(since: started), session: session)
            }
            return ToolOutput(structured: result.structured, images: result.images.map { ToolImage($0) })
        } catch {
            let failure = HostError.from(error)
            audit(host, caller: caller, op: operation.spec.name, status: "failed", channel: nil, error: failure,
                  elapsedMs: HostClock.elapsedMs(since: started), session: session)
            throw failure
        }
    }

    static func audit(_ host: ActionHost, caller: Caller, op: String, status: String, channel: ChannelUse?, error: HostError?, elapsedMs: Double, session: String) {
        guard let audit = host.audit else { return }
        let channelName = channel.map { "\($0.tier.name):\($0.mechanism)" }
        do {
            try audit.append(AuditEvent(task: nil, caller: caller.description, op: op, decision: error.map { _ in "error" } ?? "allow",
                                        channel: channelName, status: status, errorCode: error?.code.rawValue,
                                        detail: ["session": .string(session), "elapsed_ms": .number(elapsedMs)]), secrets: [])
        } catch {
            HostLog.logger("server").error("Audit record not written: \(String(describing: error), privacy: .public)")
        }
    }
}
