import Foundation
import HostKit
import XCTest
@testable import MCP

/// A server with test tools, one connection to it, and the knobs tests turn.
final class Fixture: @unchecked Sendable {
    let server: MCPServer
    let gate = Gate()
    let recorder = Recorder()
    let peer: RawPeer
    let serving: Task<Void, Never>

    /// A 1×1 PNG.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    init(tasks: TaskStore = TaskStore(), configure: (inout MCPServer.Configuration) -> Void = { _ in }) {
        var configuration = MCPServer.Configuration(name: "test-host", version: "1.0", instructions: "Test instructions")
        configure(&configuration)
        server = MCPServer(configuration: configuration, tasks: tasks)
        Fixture.registerTools(server.registry, gate: gate, recorder: recorder)
        let (clientEnd, serverEnd) = InMemoryTransport.pair()
        peer = RawPeer(clientEnd)
        let server = self.server
        serving = Task { await server.serve(serverEnd) }
    }

    /// Another connection to the same server.
    func connect() -> RawPeer {
        let (clientEnd, serverEnd) = InMemoryTransport.pair()
        let server = self.server
        Task { await server.serve(serverEnd) }
        return RawPeer(clientEnd)
    }

    static func registerTools(_ registry: ToolRegistry, gate: Gate, recorder: Recorder) {
        registry.register(MCPTool(
            name: "echo", description: "Returns its text.",
            inputSchema: ["type": "object", "properties": ["text": ["type": "string"]], "required": ["text"], "additionalProperties": false],
            annotations: .init(readOnlyHint: true))
        ) { arguments, _ in
            ToolOutput(structured: ["text": .string(try arguments.string("text")), "path": "a/b"])
        }
        registry.register(MCPTool(name: "fail")) { _, _ in
            throw HostError(.permissionDenied, "Accessibility permission is missing")
        }
        registry.register(MCPTool(name: "crash")) { _, _ in
            throw CocoaError(.fileNoSuchFile)
        }
        registry.register(MCPTool(name: "shot")) { _, _ in
            ToolOutput(structured: ["width": 1, "scale": 2.5], images: [ToolImage(png)])
        }
        registry.register(MCPTool(name: "texted")) { _, _ in
            ToolOutput(structured: ["ok": true], text: "All good")
        }
        // Runs until the gate opens; records when it starts and how it ends.
        registry.register(MCPTool(
            name: "slow", inputSchema: ["type": "object", "properties": ["tag": ["type": "string"]]], taskSupport: .optional)
        ) { arguments, context in
            let tag = (try? arguments.optionalString("tag")) ?? "slow"
            await recorder.add("\(tag):start")
            do {
                try await gate.pass()
            } catch {
                await recorder.add("\(tag):cancelled:\(context.isCancelled)")
                throw error
            }
            await recorder.add("\(tag):end")
            return ToolOutput(structured: ["tag": .string(tag)])
        }
        // Read-only and concurrent: it must not wait for `slow`.
        registry.register(MCPTool(name: "peek", annotations: .init(readOnlyHint: true), concurrent: true)) { _, _ in
            await recorder.add("peek")
            return ToolOutput(structured: ["peeked": true])
        }
        // Asks to be concurrent but is not read-only, so it runs in turn.
        registry.register(MCPTool(name: "pushy", concurrent: true)) { _, _ in
            await recorder.add("pushy")
            return ToolOutput(structured: [:])
        }
        registry.register(MCPTool(name: "progress")) { _, context in
            context.progress(1, total: 3, message: "one")
            context.progress(1, total: 3, message: "repeat, dropped")
            context.progress(2, total: 3)
            context.log(.debug, "debug line", logger: "test")
            context.log(.warning, ["note": "careful"], logger: "test")
            return ToolOutput(structured: ["done": true])
        }
        registry.register(MCPTool(name: "ask", taskSupport: .optional)) { _, context in
            let answers = try await context.requestInput(["name": ["method": "elicitation/create", "params": ["message": "Your name?"]]])
            return ToolOutput(structured: ["hello": answers["name"]?["content"]?["name"] ?? .null])
        }
        registry.register(MCPTool(name: "longjob", taskSupport: .required)) { _, _ in
            ToolOutput(structured: ["long": true])
        }
        registry.register(MCPTool(name: "badtask", taskSupport: .optional)) { _, _ in
            throw HostError(.targetUnavailable, "The app quit")
        }
    }
}
