import AppKit
import Foundation
import HostEngine
import MCP

// The app's one binary has three ways to run:
//
//   Aero              the app, which also serves the action host on its socket
//   Aero --host       the app without windows (started by the bridge): just the host, under the app's permissions
//   Aero mcp          the MCP bridge planners start: relays standard input and output to the host's socket,
//                          starting the app first when it is not running
//
// The host always runs inside the signed app, where macOS has granted Accessibility and Screen Recording.
// The bridge only relays bytes, so it needs no permission of its own.

let launchArguments = Array(CommandLine.arguments.dropFirst())
HostPaths.adoptLegacyDirectory()
HostPaths.adoptLegacyPreferences()

if launchArguments.first == "mcp" {
    let socket = launchArguments.firstIndex(of: "--socket").flatMap { launchArguments.indices.contains($0 + 1) ? launchArguments[$0 + 1] : nil }
        ?? UnixSocketServer.defaultPath
    // Start this copy of the app, never another one found by name.
    let start = MCPBridge.launchApp(Bundle.main.bundlePath, arguments: ["--host"])
    Task.detached {
        await MCPBridge.run(socketPath: socket, startHost: start)
        exit(0)
    }
    dispatchMain()
}

HostLaunch.headless = launchArguments.contains("--host")
AeroApp.main()
