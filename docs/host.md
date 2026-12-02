# The action host

Third Hand's core: a macOS action layer that any planner (Claude, ChatGPT, Codex, our own phone app,
later an on-device model) hands bounded tasks to. It does each step through the most semantic channel the
Mac offers, checks the end state itself, and records what it changed so the run can be cleaned up and undone.
It is not a planner and not a chat app.

## Modules

| Module | Owns |
|---|---|
| `HostKit` | Shared types: `JSONValue`, `Arguments`, `HostError` codes, `Element`/`Snapshot`/`WindowInfo`/`AppInfo`, `KeyChord`, `ChannelTier`, `InputDelivering`, `LedgerEntry`/`LedgerRecorder`, `TaskSpec`/`StepSpec`/`CheckSpec`/`ElementSelector`, risk categories and redaction. Foundation only. |
| `MacSystem` | Primitives every layer uses: `PrivateAPI` (resolve-once, refuse-don't-fallback), `AXElement`, `WindowServer`, `RunningApps`, `PermissionsReport`. |
| `MacAX` | Tier 2. Reading windows as elements (batched reads, whole-subtree reads, visible rows only), element ids stable per window, staleness journal, settling on accessibility notifications, menus as commands, accessibility actions. |
| `MacInput` | Tiers 3–4. Input posted to one process through SkyLight with focus-without-raise; Chromium's authentication message and primer click; foreground input that restores the user's focus and pointer; text entry order. |
| `MacDisplay` | Private virtual display, window parking for minimized and hidden windows, ScreenCaptureKit capture, Vision OCR, window geometry. |
| `MacScripting` | Tier 1. Apple Events (AppleScript and JXA) with timeouts and pid targeting, silent consent checks, scripting dictionaries (sdef) parsed into tools, Shortcuts, Safari JavaScript, App Intents metadata, URL schemes. |
| `MacData` | Tier 0. App lifecycle without stealing focus, files with backups, shell in the host's own process group, defaults, clipboard, URLs, calendars and reminders, contacts, power. |
| `HostEngine` | The driver (arc-cua's semantics), the channel router, tasks, checks, ledger and cleanup, policy, audit log, traces, kill switch, configuration. |
| `MCP` | Model Context Protocol: JSON-RPC over stdio and a local Unix socket, tools, cancellation, tasks. |
| `HostServer` | The host's MCP tools, wired to the engine. |
| `thirdhand-host` | Command-line entry: `mcp` (stdio), `serve` (socket), `bridge`, `status`. |
| `ThirdHand` | The app. It hosts the server so the host runs under the app's permissions. |

Dependencies point down only: `HostKit` ← `MacSystem` ← each `Mac*` module ← `HostEngine` ← `HostServer`.
`Mac*` modules never import each other; when one needs another's work (MacAX needs input for a click with no
accessibility action), it takes a `HostKit` protocol (`InputDelivering`, `LedgerRecorder`) that the engine supplies.

## Compatibility with arc-cua

The host's driver tools (`status`, `apps`, `windows`, `observe`, `act`, `settle`, `wait`, `commands`,
`run_command`, `release`, `screenshot`, `click_at`, `drag`, `scroll_at`, `press`, `type_text`) keep arc-cua's
names, argument schemas, result fields and error codes (see `arc-cua/src/arc_cua/mcp_server.py`). arc-cua's
benchmark harness (`arc-cua/benchmarks`, MCP path) then runs against the host unchanged: that is the parity gate
for every port. Coordinates in those tools are window-relative points as in arc-cua; inside the host they are
global screen points (`HostKit.Point`, top-left origin).

## Conventions

- Swift 5 language mode. Types that cross modules are `Sendable`. Each app's accessibility traffic goes through
  one serial queue with a messaging timeout (0.25–1 s), so one hung app cannot stall another.
- Fail with `HostError` and a stable code. Never fall back silently from a private API: throw
  `private_api_unavailable` and let the router pick another channel.
- Settle on events (accessibility notifications, web load constants), not fixed sleeps. Where a short poll is
  unavoidable, bound it and say why.
- Anything that changes the Mac reports a `LedgerEntry` with an `Undo` when it can be reversed.
- Never log secrets or screen contents to the unified log (`HostLog`). The audit log and traces redact.
- Never drive Terminal apps, Third Hand itself, or security prompts (SecurityAgent, loginwindow, TCC dialogs).
- Comments say why, not what. Keep public APIs small and documented with one-line `///` comments.

## Tests

- `swift test --filter <Module>Tests` must pass with no permissions and no apps touched.
- Live tests drive real apps. They run only with `THIRDHAND_LIVE=1` (`XCTSkipUnless`). Tests that take the
  foreground or move the user's pointer also need `THIRDHAND_LIVE_FOREGROUND=1`.
- Live tests start their own app instance (`open -n -g -F`, a temporary document, window restoration off),
  target it by pid, and quit it afterwards. They never touch the user's documents, windows or settings, and
  they restore the clipboard if they change it. Finder is read-only.
- Apple Events consent is checked silently first (`AEDeterminePermissionToAutomateTarget` with
  `askUserIfNeeded: false`); a test that would prompt skips instead.
