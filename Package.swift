// swift-tools-version: 5.9
import PackageDescription

// Third Hand's action host: a macOS layer that planners hand tasks to.
// Each step goes down a channel ladder (data APIs and shell, app scripting,
// accessibility, per-process input, foreground input, vision), is checked, and
// is recorded in a ledger so the run can be cleaned up and undone.
//
//   HostKit       shared types: snapshots, keys, ledger, tasks, risk (Foundation only)
//   MacSystem     primitives every layer uses: private symbols, AX elements, windows, apps, permissions
//   MacAX         tier 2: reading the accessibility tree, settling, staleness, menus
//   MacInput      tiers 3-4: per-process (SkyLight) and foreground input, text entry
//   MacDisplay    virtual display, window parking, ScreenCaptureKit capture, Vision OCR
//   MacScripting  tier 1: Apple Events, scripting dictionaries, Shortcuts, App Intents, URL schemes
//   MacData       tier 0: app lifecycle, files, shell in a pty, defaults, clipboard, calendars, contacts
//   HostEngine    the driver, channel router, tasks, checks, ledger, policy, audit, traces
//   MCP           Model Context Protocol over stdio and a local socket
//   HostServer    the host's MCP tools
let package = Package(
    name: "ThirdHand",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "thirdhand-host", targets: ["thirdhand-host"]),
        .library(name: "HostServer", targets: ["HostServer"]),
    ],
    targets: [
        .target(name: "HostKit", path: "Sources/HostKit"),
        .target(name: "MacSystem", dependencies: ["HostKit"], path: "Sources/MacSystem"),
        .target(name: "MacAX", dependencies: ["HostKit", "MacSystem"], path: "Sources/MacAX"),
        .target(name: "MacInput", dependencies: ["HostKit", "MacSystem"], path: "Sources/MacInput"),
        .target(name: "MacDisplay", dependencies: ["HostKit", "MacSystem"], path: "Sources/MacDisplay"),
        .target(name: "MacScripting", dependencies: ["HostKit", "MacSystem"], path: "Sources/MacScripting"),
        .target(name: "MacData", dependencies: ["HostKit", "MacSystem"], path: "Sources/MacData"),
        .target(
            name: "HostEngine",
            dependencies: ["HostKit", "MacSystem", "MacAX", "MacInput", "MacDisplay", "MacScripting", "MacData"],
            path: "Sources/HostEngine"
        ),
        .target(name: "MCP", dependencies: ["HostKit"], path: "Sources/MCP"),
        .target(name: "HostServer", dependencies: ["HostKit", "HostEngine", "MCP"], path: "Sources/HostServer"),
        .executableTarget(name: "thirdhand-host", dependencies: ["HostServer"], path: "Sources/thirdhand-host"),
        .executableTarget(name: "ThirdHand", dependencies: ["HostServer", "HostEngine", "MCP"], path: "Sources/ThirdHand"),

        .testTarget(name: "ThirdHandTests", dependencies: ["ThirdHand"]),
        .testTarget(name: "HostKitTests", dependencies: ["HostKit"]),
        .testTarget(name: "MacSystemTests", dependencies: ["MacSystem"]),
        .testTarget(name: "MacAXTests", dependencies: ["MacAX"]),
        .testTarget(name: "MacInputTests", dependencies: ["MacInput"]),
        .testTarget(name: "MacDisplayTests", dependencies: ["MacDisplay"]),
        .testTarget(name: "MacScriptingTests", dependencies: ["MacScripting"]),
        .testTarget(name: "MacDataTests", dependencies: ["MacData"]),
        .testTarget(name: "HostEngineTests", dependencies: ["HostEngine"]),
        .testTarget(name: "MCPTests", dependencies: ["MCP"]),
        .testTarget(name: "HostServerTests", dependencies: ["HostServer"]),
    ]
)
