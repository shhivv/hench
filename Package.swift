// swift-tools-version: 5.9
import PackageDescription

// Aero: a personal concierge you text from the iPhone; the Aero app is its Mac side, built on Aero SDK, the layer
// any planner or app hands Mac tasks to.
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
//   MacData       tier 0: app lifecycle, files, shell in a pty, defaults, clipboard, calendars, contacts, maps, weather
//   HostEngine    the driver, channel router, tasks, checks, ledger, policy, audit, traces
//   MCP           Model Context Protocol over stdio and a local socket
//   AeroSDK       Aero SDK's MCP server: every operation and the task tools, for other apps to use
//   AeroBrowser   Aero's own browser: a WebKit page in the app, with its own sign-ins, that Claude uses with no screen
//   AeroLink      the iPhone app's link to the Mac: pairing, TLS WebSocket, the planners (Claude Code, the Claude API), approvals, live view,
//                 texting first (new mail, follow-ups)
//   Aero          the Aero app: the personal concierge, and the signed process that hosts Aero SDK
//   aero-sdk      command line: bridge to the running Aero, or serve in-process for development
let package = Package(
    name: "Aero",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "aero-sdk", targets: ["aero-sdk"]),
        .library(name: "AeroSDK", targets: ["AeroSDK"]),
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
        .target(name: "AeroSDK", dependencies: ["HostKit", "HostEngine", "MCP"], path: "Sources/AeroSDK"),
        .target(name: "AeroBrowser", dependencies: ["HostKit", "HostEngine"], path: "Sources/AeroBrowser"),
        .target(name: "AeroLink", dependencies: ["HostKit", "MacSystem", "MacDisplay", "MacScripting", "MacData", "HostEngine", "MCP", "AeroBrowser"],
                path: "Sources/AeroLink",
                // Aero Cloud's CloudKit schema, imported with cktool, not built.
                exclude: ["Cloud/schema.ckdb"]),
        .executableTarget(name: "aero-sdk", dependencies: ["AeroSDK"], path: "Sources/aero-sdk"),
        .executableTarget(name: "Aero", dependencies: ["AeroSDK", "AeroLink", "AeroBrowser", "HostEngine", "MacScripting", "MCP"], path: "Sources/Aero"),

        .testTarget(name: "AeroTests", dependencies: ["Aero"]),
        .testTarget(name: "HostKitTests", dependencies: ["HostKit"]),
        .testTarget(name: "MacSystemTests", dependencies: ["MacSystem"]),
        .testTarget(name: "MacAXTests", dependencies: ["MacAX"]),
        .testTarget(name: "MacInputTests", dependencies: ["MacInput"]),
        .testTarget(name: "MacDisplayTests", dependencies: ["MacDisplay"]),
        .testTarget(name: "MacScriptingTests", dependencies: ["MacScripting"]),
        .testTarget(name: "MacDataTests", dependencies: ["MacData"]),
        .testTarget(name: "HostEngineTests", dependencies: ["HostEngine"]),
        .testTarget(name: "MCPTests", dependencies: ["MCP"]),
        .testTarget(name: "AeroSDKTests", dependencies: ["AeroSDK", "HostEngine", "HostKit", "MCP"]),
        .testTarget(name: "AeroBrowserTests", dependencies: ["AeroBrowser", "HostEngine", "HostKit"]),
        .testTarget(name: "AeroLinkTests", dependencies: ["AeroLink", "AeroSDK", "HostEngine", "HostKit", "MacScripting"]),
    ]
)
