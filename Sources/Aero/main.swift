import AppKit
import Foundation
import HostEngine
import MCP

// The app's one binary has four ways to run:
//
//   Aero              the app, which also serves the action host on its socket
//   Aero --host       the app without windows (started by the bridge): just the host, under the app's permissions
//   Aero mcp          the MCP bridge planners start: relays standard input and output to the host's socket,
//                          starting the app first when it is not running
//   Aero claude-key   set (the key on standard input), clear or status: the Anthropic API key Aero's own planner
//                          uses instead of Claude Code (kept in the Keychain, for this app only; restart Aero after)
//   Aero composio-key set (the key on standard input), clear or status: the Composio API key Aero's email tools
//                          use (kept in the Keychain, for this app only)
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

if launchArguments.first == "claude-key" {
    switch launchArguments.dropFirst().first {
    case "set":
        let key = (readLine(strippingNewline: true) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("sk-") else {
            FileHandle.standardError.write(Data("That doesn't look like an Anthropic API key (sk-…). Nothing was saved.\n".utf8))
            exit(1)
        }
        do {
            try KeychainHelper.saveClaudeKey(key)
            print("Saved. Restart Aero to think with the Claude API instead of Claude Code.")
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    case "clear":
        KeychainHelper.deleteClaudeKey()
        print("Cleared. Restart Aero to think with Claude Code again.")
    case "status":
        print(KeychainHelper.claudeKey() == nil ? "No key: Aero thinks with Claude Code." : "A key is saved: Aero thinks with the Claude API.")
    default:
        FileHandle.standardError.write(Data("Usage: Aero claude-key set|clear|status (set reads the key from standard input)\n".utf8))
        exit(2)
    }
    exit(0)
}

if launchArguments.first == "composio-key" {
    switch launchArguments.dropFirst().first {
    case "set":
        let key = (readLine(strippingNewline: true) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains(" ") else {
            FileHandle.standardError.write(Data("Paste the Composio API key on standard input. Nothing was saved.\n".utf8))
            exit(1)
        }
        do {
            try ComposioKeychain.save(apiKey: key)
            print("Saved. Ask Aero on your phone to connect your Gmail.")
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    case "clear":
        ComposioKeychain.delete()
        print("Cleared. Aero's email tools are off.")
    case "status":
        print(ComposioKeychain.load() == nil ? "No key: Aero's email tools are off." : "A key is saved: Aero's email tools are on.")
    default:
        FileHandle.standardError.write(Data("Usage: Aero composio-key set|clear|status (set reads the key from standard input)\n".utf8))
        exit(2)
    }
    exit(0)
}

HostLaunch.headless = launchArguments.contains("--host")
AeroApp.main()
