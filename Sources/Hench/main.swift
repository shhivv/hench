import HenchLink
import AppKit
import Foundation
import HostEngine
import MCP

// The app's one binary has six ways to run:
//
//   Hench              the app, which also serves the action host on its socket
//   Hench --host       the app without windows (started by the bridge): just the host, under the app's permissions
//   Hench mcp          the MCP bridge planners start: relays standard input and output to the host's socket,
//                          starting the app first when it is not running
//   Hench claude-key   set (the key on standard input), clear or status: the Anthropic API key Hench's own planner
//                          uses instead of Claude Code (kept in the Keychain, for this app only; restart Hench after)
//   Hench --lid-helper the root LaunchDaemon that keeps the computer awake with its lid closed (LidHelper.swift),
//                          started by launchd once the person allows it
//   Hench compute      code the planner runs (run_code), read on standard input, in macOS's pure-computation
//                          sandbox: no files, network or apps (Compute.swift)
//
// The host always runs inside the signed app, where macOS has granted Accessibility and Screen Recording.
// The bridge only relays bytes, so it needs no permission of its own.

let launchArguments = Array(CommandLine.arguments.dropFirst())

// Code to run locks itself away before anything else happens: it touches nothing of the person's.
if launchArguments.first == "compute" { Compute.runChild() }

// The helper runs as root: before anything that reads or moves the person's files or preferences.
if launchArguments.first == LidHelperNames.argument { LidHelperDaemon.run() }

let movedFromEarlierName = HostPaths.adoptEarlierName()
HostPaths.adoptLegacyPreferences()
HostPaths.forgetRetiredPreferences()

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
            print("Saved. Restart Hench to think with the Claude API instead of Claude Code.")
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    case "clear":
        KeychainHelper.deleteClaudeKey()
        print("Cleared. Restart Hench to think with Claude Code again.")
    case "status":
        print(KeychainHelper.claudeKey() == nil ? "No key: Hench thinks with Claude Code." : "A key is saved: Hench thinks with the Claude API.")
    default:
        FileHandle.standardError.write(Data("Usage: Hench claude-key set|clear|status (set reads the key from standard input)\n".utf8))
        exit(2)
    }
    exit(0)
}

for path in movedFromEarlierName { Log.info("Moved to \(path)") }

// "Erase everything" (Settings) erased Hench's copy in iCloud and left the rest to the app's next launch, before
// anything opens a file. Only the app does it: the bridge and claude-key never touch Hench's data.
if HostRuntime.finishErase() { Log.info("Erased everything") }
HostLaunch.headless = launchArguments.contains("--host")
// Hench reopens no windows of its own accord. Without this, after it ends abnormally macOS asks whether to reopen
// them, and Hench can't finish starting, or answer the iPhone, until someone at the Mac answers.
UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
// Asking the first time which browser to use gave way to Hench deciding: Settings shows that, not an empty choice.
if UserDefaults.standard.string(forKey: WebBrowserChoice.key) == "ask" {
    UserDefaults.standard.removeObject(forKey: WebBrowserChoice.key)
}
HenchApp.main()
