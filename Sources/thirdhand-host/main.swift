import AppKit
import Foundation
import HostEngine
import HostKit
import HostServer
import MCP

// thirdhand-host: the action host from a terminal.
//
//   thirdhand-host mcp              serve MCP on standard input and output, in this process
//   thirdhand-host serve [--socket PATH]   serve MCP on the local socket, in this process
//   thirdhand-host bridge [--socket PATH] [--app NAME]   relay standard input and output to the app's socket
//   thirdhand-host status           print what the host can do on this Mac
//   thirdhand-host tools            list the host's operations
//
// In-process commands run under this terminal's permissions; the app runs the host under its own.

let usage = """
usage: thirdhand-host mcp | serve [--socket PATH] | bridge [--socket PATH] [--app NAME] | status | tools
"""

func option(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
    return arguments[index + 1]
}

func makeHost() -> ActionHost {
    let host = ActionHost()
    HostSetup.install(on: host)
    return host
}

/// Run `body` while the main thread runs AppKit's run loop: NSWorkspace, accessibility observers and
/// ScreenCaptureKit all deliver on it.
func runWithMainLoop(_ body: @escaping @Sendable () async -> Int32) -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    MainActor.assumeIsolated { HostSetup.prepareMainThread() }
    Task.detached {
        let status = await body()
        exit(status)
    }
    app.run()
    exit(0)
}

func printJSON(_ value: JSONValue) {
    FileHandle.standardOutput.write(Data((value.jsonString(pretty: true) + "\n").utf8))
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "mcp":
    runWithMainLoop {
        let host = makeHost()
        await host.start()
        let server = HostServer(host: host)
        await server.serveStandardIO()
        await server.shutdown()
        return 0
    }
case "serve":
    runWithMainLoop {
        let host = makeHost()
        await host.start()
        let server = HostServer(host: host)
        do {
            try server.listen(path: option("--socket", in: arguments) ?? UnixSocketServer.defaultPath, policy: .sameUser)
        } catch {
            FileHandle.standardError.write(Data("thirdhand-host: \(error)\n".utf8))
            return 1
        }
        while true { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
    }
case "bridge":
    runWithMainLoop {
        let socket = option("--socket", in: arguments) ?? UnixSocketServer.defaultPath
        await MCPBridge.run(socketPath: socket, startHost: MCPBridge.launchApp(option("--app", in: arguments) ?? "Third Hand"))
        return 0
    }
case "status":
    runWithMainLoop {
        let host = ActionHost(options: .init(startKillSwitch: false))
        HostSetup.install(on: host)
        printJSON(host.statusReport())
        return 0
    }
case "tools":
    let host = makeHost()
    for operation in host.operations.all {
        print("\(operation.spec.name)\t\(operation.spec.opClass.rawValue)\t\(operation.spec.title)")
    }
default:
    FileHandle.standardError.write(Data(usage.utf8))
    exit(64)
}
