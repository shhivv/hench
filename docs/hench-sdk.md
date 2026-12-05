# Hench SDK

Hench SDK is the action layer under Hench, and the way other apps act on the Mac through it: any planner or app
(Claude, a phone app, later an on-device model) hands it bounded tasks. It does each step through
the most semantic channel the Mac offers, checks the end state itself, and records what it changed so the run
can be cleaned up and undone. It is not a planner and not a chat app: Hench, the personal concierge, is one of its
clients. In these docs, "the host" means Hench SDK running in a process.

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
| `HenchSDK` | The MCP server other apps connect to (`HenchServer`): every operation and the task tools, wired to the engine. |
| `hench-sdk` | Command-line entry for development: `mcp` (stdio), `serve` (socket), `bridge`, `status`, `tools`. Runs under the terminal's permissions. |
| `HenchBrowser` | Hench's own browser: one WebKit page in the app, off screen, with its own persistent sign-ins (a `WKWebsiteDataStore` of its own), read and driven by a page script in its own JavaScript world. The `web_*` operations. |
| `HenchLink` | The iPhone app's link to the Mac (docs/hench-link.md): pairing, WebSocket over pinned TLS, Hench Cloud through the person's iCloud, Claude (through Claude Code or the Claude API), approvals relayed to the phone, the live view, texting first. |
| `Hench` | The app: the personal concierge's Mac side. It runs Hench Link and hosts Hench SDK, so the SDK runs under the app's permissions; its window shows what Hench did on the Mac (following the conversation in-process); `Hench mcp` is the bridge other apps start. |

Dependencies point down only: `HostKit` ← `MacSystem` ← each `Mac*` module ← `HostEngine` ← `HenchSDK` ← `Hench`.
`Mac*` modules never import each other; when one needs another's work (MacAX needs input for a click with no
accessibility action), it takes a `HostKit` protocol (`InputDelivering`, `LedgerRecorder`) that the engine supplies.

## Running it

Hench SDK always runs inside the signed Hench app, where macOS has granted Accessibility, Screen Recording and the rest
to Hench. A planner never needs permissions of its own: it starts the bridge, which relays MCP between its
standard input and output and the app's socket (`~/Library/Application Support/Hench/SDK/mcp.sock`, mode 0600), and
starts the app with `--host` (no windows, no Dock icon) when it is not running. The socket accepts only processes
of the same user signed by the app's own team.

```sh
# Claude Code
claude mcp add hench -- "/path/to/Hench.app/Contents/MacOS/Hench" mcp
# Any MCP client: the command is the same
"/path/to/Hench.app/Contents/MacOS/Hench" mcp
```

For development, `swift build --product hench-sdk` and `.build/debug/hench-sdk mcp` run the host in the
terminal's own process, with the terminal's permissions; `hench-sdk tools` lists the operations.

## What planners get

A planner either calls tools one at a time, or hands the host a whole task (`run_task`) with steps, checks and
a cleanup mode, and polls it with `get_task`. Each step's `op` is one of the tools below, so a planned step and a
direct call do the same thing under the same policy.

| Tier | Tools |
|---|---|
| 0 data | `app_open`, `app_quit`, `app_hide`, `app_unhide`, `open_url`, `file_read`, `file_write`, `file_list`, `file_stat`, `file_move`, `file_trash`, `file_mkdir`, `file_search`, `shell_run`, `defaults_read`, `defaults_write`, `clipboard_read`, `clipboard_write`, `calendar_events`, `calendar_create_event`, `reminders_list`, `reminders_create`, `contacts_search`, `system_state` |
| 1 email | `email_status`, `email_search`, `email_read`, `email_draft`, `email_send`, `email_reply`: the person's email through the Mail app (see below) |
| 1 scripting | `app_profile`, `script_commands`, `script_call` (a command from the app's dictionary as a typed Apple Event), `run_script` (AppleScript or JXA), `browser_tabs`, `browser_open_tab`, `browser_close_tab`, `safari_js`, `shortcuts_list`, `shortcuts_run` |
| 2 accessibility | arc-cua's `observe`, `act`, `settle`, `wait`, `commands`, `run_command`, `windows`, `apps`, `release`, `status` |
| 3 input to one process | arc-cua's `click_at`, `drag`, `scroll_at`, `press`, `type_text` (hidden from remote callers unless allowed) |
| 5 vision | `screenshot`, `read_text` (Vision OCR, with bounds `click_at` takes) |
| tasks | `run_task`, `get_task`, `respond_task`, `cancel_task`, `list_tasks`, `undo_task`, `session_cleanup`, `session_allow_risks`, `host_status` |

Email goes through the Mail app on the Mac, with whatever accounts the person added there (Gmail, iCloud, work), so
no hosted service is involved. The host runs fixed AppleScript against Mail's scripting dictionary in its own process,
which holds the Automation permission for Mail, never Mail's window; Mail is started hidden when a call needs it.
`email_status` says whether Mail is installed and running, whether Hench may control it, and lists its accounts and
mailboxes. `email_search` filters in Mail with one `whose` clause per mailbox (every inbox by default; the last 30 days
unless `since` says otherwise; sender, subject or body; unread only), returns the newest first with a short preview,
and gives each message an id built from its mailbox and Message-ID header, which `email_read` (headers, plain-text
body, attachment names), `email_reply` and `email_draft` take. `email_send` and `email_reply` carry the send risk and
wait for the person's approval, which names the account it goes out from and shows the recipients, subject and first
line; drafts send nothing. Nothing makes macOS ask for consent: when Hench isn't allowed to control Mail, or Mail has no
account, calls fail saying what the person should do (allow Hench's apps in its settings or System Settings › Privacy &
Security › Automation; add the account in Mail). `MailWatcher` asks Mail for the inboxes' unread count every two
minutes while Mail runs and looks for new mail when it has changed (and every ten minutes in any case), for messages
Hench starts itself, keeping its watermark in Hench's support folder.

The Hench app adds `follow_up` (tier 0): `schedule` (`at`, an ISO 8601 time or a time from now such as "in 2 hours";
`about`; `kind` `reminder`, `check`, `task` or `watch`, with `every`, `until` and `then` for a watch), `list` and
`cancel` (`id`), kept in Hench's support folder, and `morning_brief` (`status`, `on`, `off`, `set` with `at`). When one
is due, Hench texts the person, or does the work (see hench-proactive.md).

The Hench app also adds texts (module `HenchLink`, `Messages/`). `messages_read` reads Messages' own database
(`~/Library/Messages/chat.db`, read only), which needs Full Disk Access: with nothing else, the recent conversations
(who, named from Contacts, who wrote last, unread texts from them, the last text, and a chat id); with `with` (a name,
number, email or group name), that conversation oldest first; with `search`, texts holding every word; `days` (14 by
default) and `limit`. Texts newer Messages keeps only in `attributedBody` are decoded from it; tapbacks are left out.
`messages_send` texts a phone number or email (`to`), or a conversation (`chat`, for groups), through the Messages app
with fixed AppleScript, on iMessage and else SMS through their iPhone. It carries the send risk and waits for the
person's approval, which names the person and shows the text. Messages is started hidden when it isn't running; Hench
asks for Automation for Messages at setup and in Settings, with the other apps. Without Full Disk Access reading fails
`consent_required`, saying where to turn it on. The terminal host has no way to text anyone, so it doesn't offer it.

And notes (`Notes/`), kept in the Notes app as the person would keep them, through fixed AppleScript and Automation for
Notes (asked for at setup and in Settings, with the other apps; Notes is started hidden). `notes_write` adds: a new note
(`title`, then `text`, as Notes' HTML: the title in bold, a line each, `- ` lines as a list) in the default folder or
in `folder` (made if there's none by that name), or, with `note` (an id from `notes_read`, or an exact title, the
newest outside Recently Deleted when titles repeat), the text at the end of that note. It asks nothing first: it only
adds what they asked to keep, where they'll see it. It never rewrites a locked note, nor one with pictures or files,
which setting a note's body could drop: it says to make a new note instead. `notes_read` gives the 20 most recently
changed notes (with `search`, those with it in their title or text), each with an id, folder, when it changed and
its first 200 characters; with `note`, that note's whole text. Planners are told to do what the person would do,
where they would: something to note down goes in Notes, a to-do in Reminders, a date in their calendar.

The app also offers `run_code` (`code`, JavaScript; `data`, any JSON; `files`, up to five paths of CSV, TSV, JSON or
text files), for working things out: sums, averages, totals by category, trends, a budget. Hench reads the files
itself, through policy as `file_read` does (an `.xlsx` or `.numbers` file is refused with how to export it as CSV), and
the code gets them as `files[name]`, CSV and TSV also as rows with numbers already numbers (`tables[name]`), and JSON
parsed (`json[name]`). It runs in a copy of Hench started as `Hench compute`, which reads the job on standard input,
loads JavaScriptCore and the helpers (`sum`, `mean`, `median`, `percentile`, `stdev`, `groupBy`, `sumBy`, `sortBy`,
`parseCSV`, `table`, `money`, `days`…), then locks itself in macOS's pure-computation sandbox (`sandbox_init` with
`kSBXProfilePureComputation`: no files, network, apps or other processes; if that fails, nothing runs) before running
anything. Hench kills it after 20 seconds. The answer is what the code returns (or its last expression), as JSON, up to
20,000 characters, with what it printed (200 lines at most) and, when it failed, the error and the line in their code.
Its step reads "Working out the numbers".
It also adds `wait_for_unlock` (`task`: what's left), which a planner calls only while the screen is locked, for work
that can only be done in a window; Hench texts the person and starts the planner again once it's unlocked (see
hench-link.md, "When the computer is locked"). And `choose_browser` (`browser`: `hench`, `theirs` or `auto`), which a planner
calls once the person says which browser to always use for websites (see hench-link.md, "Which browser").

The Hench app also offers its own browser (module `HenchBrowser`), which needs no screen and never shows anything:
`web_open` (http or https), `web_read` (the page as compact text: words, headings, and each control as
`[e12] button "Send"` with its value; long pages in parts, `from` the last `next`), `web_click`, `web_type` (`submit`
presses Return), `web_select` (a list's option by label or value), `web_scroll` (screens, or a ref into view),
`web_back`, `web_forward` and `web_snapshot` (a PNG). Actions return the page as it is afterwards unless `read` is
false. Refs last while the page does; a ref from a page that has gone fails `stale_state`. Password fields, fields
marked `one-time-code` or `cc-number`/`cc-csc`/`cc-exp`, and fields a sign-in filled only ever read as `(filled)` or
`(empty)`, and `web_type` refuses a password field (`policy_denied`): the person signs in from their iPhone
(`request_sign_in`, hench-link.md), or else in the browser's window (Window › Hench's Browser, or Settings). Reading is `observe`; acting is `act` aimed at "Hench's browser", so the
usual policy and approvals apply: a click or Return that submits a form is judged by the control's label, the form's
name and where it goes (`/checkout`, `/send`, `delete-account`), and the submit button's label, with "book", "book
now", "reserve" and "confirm booking" counted as `purchase`; any other click by its label alone. Pages keep running
off screen: WebKit's background throttling (`inactiveSchedulingPolicy`) and its window occlusion check are off, so
pages see themselves as shown, and timers and animation frames run. Alerts are answered OK and confirms Cancel, and
Claude is told what they said. A link that opens a new window opens in the same page. For the person's iPhone to sign
in, `HenchBrowser.signInFields()` finds the sign-in form (password field, username by `autocomplete` or the text field
before the password, one-time code by `autocomplete`, a short numeric field, or a name like `code`/`otp`) and
`fillSignIn(username:password:code:)` fills it as typing would (the native value setter, then `input` and `change`)
and submits it; the values go to the page only as script arguments, and are never logged or read back.

Tools that need the screen (`windows`, `observe`, `settle`, `wait`, `act`, `run_command`, `screenshot`, `read_text`,
`click_at`, `drag`, `scroll_at`, `press`, `type_text`: `OperationSpec.needsScreen`) fail at once with `screen_locked`
while the screen is locked (`CGSSessionScreenIsLocked`; `ScreenLockSource`, injectable), as tool calls and as task
steps, and say so in their descriptions, so a planner prefers the rest, which works while the screen is locked.

Every result names the channel that did the work (`channel: {tier, mechanism}`), so a run's channel mix can be
measured. Checks for `expect` and `verification` read the Mac again, independently of the step: `app_running`,
`window_exists`, `element_exists`, `element_value`, `menu_checked`, `text_visible`, `clipboard_equals`,
`defaults_equals`, `url_matches`, `file_exists`, `file_contains`, `file_matches_json`, `equals`, `all`, `any`,
`not`. None runs scripts or commands, so a check can never do what policy would refuse a step.

Everything a step changes is recorded with how to undo it: apps launched are quit, windows parked out of sight are
put back, files are restored from backups, settings and the clipboard get their old values, tabs the host opened
are closed (never a tab it cannot tell from the user's), and focus goes back to the user's app unless the user has
used the Mac since. `cleanup: restore` undoes what should not outlive the task; `undo_all` undoes everything;
`keep` leaves the changes; `undo_task` undoes chosen entries later. Whatever the mode, a parked window always goes
back, the user's focus and clipboard are restored, and nothing is left on the virtual display. When a planner
disconnects, its session is cleaned up as `keep`. Actions policy holds back wait for the person, in a panel on the Mac
that takes no focus or on a paired iPhone; the planner that started a task can never approve it. In the Hench app, a
risky action the planner did not allow asks the person instead of failing (the terminal host, `hench-sdk`, refuses it).
A click by coordinates is judged by the control under the point, as an act click is. Administrators configure all of this
with managed preferences (see hench-sdk-config.md).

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
- Never drive Terminal apps, Hench itself, or security prompts (SecurityAgent, loginwindow, TCC dialogs).
- Comments say why, not what. Keep public APIs small and documented with one-line `///` comments.

## Tests

- `swift test --filter <Module>Tests` must pass with no permissions and no apps touched.
- Live tests drive real apps. They run only with `HENCH_LIVE=1` (`XCTSkipUnless`). Tests that take the
  foreground or move the user's pointer also need `HENCH_LIVE_FOREGROUND=1`.
- Live tests start their own app instance (`open -n -g -F`, a temporary document, window restoration off),
  target it by pid, and quit it afterwards. They never touch the user's documents, windows or settings, and
  they restore the clipboard if they change it. Finder is read-only.
- `~/Desktop/code/arc-cua/.venv/bin/python -B Benchmarks/arc_parity.py workflows --reps 3` runs arc-cua's own
  benchmarks against the host and arc-cua side by side: the parity gate. Keep the Mac unlocked and alone.
- Apple Events consent is checked silently first (`AEDeterminePermissionToAutomateTarget` with
  `askUserIfNeeded: false`); a test that would prompt skips instead.
