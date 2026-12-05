# Hench Link: the iPhone app and the Mac

Hench Link is how the Hench iPhone app talks to the Mac that hosts Hench. Hench is the user's personal concierge: they text
it, as they would a person, in one ongoing conversation. It answers, remembers and acts for them with what it has
access to: the web, their email, and their computer. When a message needs something done on the computer, Hench does it
through Hench SDK, in the user's own apps and browser, where the user is already signed in; the phone can show that work
(each step, and a live picture), and asks the user to allow anything risky. The Mac is also Hench's host: it holds
the conversation, the memory and the files, because it has the room. In the app, the computer is something Hench can
use, not where Hench is.

```
iPhone (Expo app)  ── TLS, pinned ──►  Hench.app on the Mac
                                        ├─ Link server (this protocol)
                                        ├─ Planner: Claude, through a harness (Claude Code, or the Claude API)
                                        │     └─ MCP ──► Hench SDK (the actions, policy, approvals, ledger)
                                        └─ Live view: ScreenCaptureKit frames of the target window
```

This document is the contract between the Mac (`Sources/HenchLink`, started by the Hench app) and the iPhone app
(`Mobile/`).
Both sides follow it exactly; a change to it changes both.

## Transport and security

- The Mac listens on TCP port **47800** (the next free port up to 47809 if it is taken) on every interface, and
  speaks **WebSocket over TLS** (TLS 1.2 minimum, 1.3 preferred) at path `/v1`. Text frames only; each frame is one
  JSON object.
- The Mac's TLS identity is a **self-signed ECDSA P-256 certificate**, made once and kept in the login keychain
  (label `Hench Link`). Its **fingerprint** is the SHA-256 of the certificate's DER, encoded base64url without
  padding. The phone **pins** it: a connection whose leaf certificate has another fingerprint is dropped before
  anything is sent. No certificate authority is involved, and no other certificate is accepted.
- The phone tries the addresses the QR code listed, in order, and remembers the last one that worked. The first is
  the Mac's Bonjour host name (`name.local`), which follows the Mac when its IP address changes. Away from home it
  reaches the Mac at any listed address that is reachable, for example a Tailscale address.
- Away from the Mac's network, the phone reaches it through the person's own iCloud: the same requests and pushes,
  as CloudKit records (`hench-cloud.md`). No server of ours sits between them. The phone tries the local network
  first and starts iCloud as well after 1.5 seconds, or at once when no listed address answers; the first to open is
  used and the other closed.

## Pairing

1. On the Mac, **Hench › Pair iPhone…** shows a QR code (and Copy Link, for the Simulator) for

   ```
   hench://pair?v=1&id=<mac id>&n=<mac name>&h=<host>,<host>…&p=<port>&fp=<fingerprint>&c=<pairing code>
   ```

   Values are percent-encoded. `h` lists every address worth trying, best first: the Bonjour host name
   (`name.local`), the LAN IPv4 addresses, then any Tailscale (`100.64.0.0/10`) address. The **pairing code** is
   128 random bits, base64url, valid for **5 minutes** and **one use**. The Mac ID is a UUID made once per Mac.
   The phone ignores any other parameter (a code from an older Mac may carry `k` and `r`, for a relay Hench no
   longer has).
2. The phone scans it, connects to the first host that completes TLS with the pinned fingerprint, and sends
   `pair` (below). The Mac checks the code, makes a **device token** (256 random bits, base64url), stores only its
   SHA-256, and answers `paired` with the token. The phone keeps the Mac's record and the token in the iOS Keychain
   (`expo-secure-store`). The connection is now authenticated.
3. Every later connection starts with `hello`, carrying the device ID and token.
4. The Mac lists paired devices and can revoke one; revoking closes its connections at once. Pairing and every
   connection are recorded in the audit log, with the device name as the caller.
   iOS keeps Keychain items after an app is deleted, so the first launch of a new install clears what an earlier
   install left (`FreshInstall` in `CloudNotifications.swift`, before React Native starts): installing Hench again starts at Set Up.

Until a connection is authenticated, the Mac accepts only `pair` or `hello`, as the first message, within 10
seconds; anything else closes it with `unauthorized`. Five failed attempts from one address in a minute block that
address for a minute.

### Before pairing: Set Up, Claude, and the demo

With no computer yet, the app opens on Set Up (`Mobile/src/app/connect.tsx`). It starts with Hench itself: a
concierge they text, what it does, and that it asks before it sends, buys or deletes anything (**Get Started**). Then
it asks that they agree to what Hench sends Claude (Anthropic), under "Hench uses Claude": what they text and what it reads to do the job, from their own computer, through their
own Claude account (`Mobile/src/state/consent.ts`, kept in the Keychain; the privacy policy is linked, and is also
in Hench's details). Forget This iPhone takes the agreement back, so Set Up asks again. Then it looks
on their Apple ID (docs/hench-cloud.md): with one Mac with Hench it connects, with more they pick, and with none it
says to open Hench there and keeps looking. **Scan a Code** is the way when iCloud can't help: signed out, a Mac that
doesn't allow iPhones, another Apple ID. Under it, "Get Hench for Mac" links the site, and **Try without a Mac**
(also beside Agree on the first screen) starts the demo.

The demo is a stand-in Mac inside the app (`Mobile/src/link/demo.ts`), with a row of things to try over the composer
and "Demo" under Hench's name. It answers this protocol through the same `Connection`, so every screen is the real
one: the conversation, steps, the live picture (the mock Mac's frames, `Mobile/tools/make-demo-frames.mjs`),
approvals (Face ID for a purchase) and cards. It knows an email to Sam, ordering a book, the weather, a place for
dinner and remembering something; anything else gets a list of those. Nothing leaves the iPhone, nothing is saved
(its "Mac" record has `demo: true` and isn't written to the Keychain), and notifications aren't offered. Setting up a
Mac is under Hench's first message in the demo (`Mobile/src/ui/setup/SetupCards.tsx`: agreeing to Claude, then their
Mac with **Set Up**, or Scan a Code); that ends it, and if it fails the demo carries on. Hench's details say **Leave
the Demo**, which goes back to Set Up, as forgetting a Mac does. It is how App Review, who has no Mac with Hench,
tries the app.

## Messages

Every message is a JSON object with a `type`. The phone's requests carry an `id` (a string it chooses); the Mac
answers each with a `result` carrying the same `id`. Messages the Mac sends on its own (`event`, `frame`,
`status`) carry no `id`; an `action` carries the id its `action.result` answers with. Field names are snake_case. Times are milliseconds since 1970 (`at`, `*_at`).

### Authentication

```jsonc
// phone → Mac, first message on a new pairing
{"type": "pair", "id": "1", "code": "<pairing code>", "protocol": 1,
 "device": {"id": "<uuid made once per install>", "name": "Shiv's iPhone", "model": "iPhone17,1", "os": "iOS 27.2",
            "app_version": "1.0.0"}}
// Mac → phone
{"type": "result", "id": "1", "ok": true,
 "data": {"device_token": "<token>", "mac": {"id": "<mac id>", "name": "Shiv's MacBook Pro"}, "protocol": 1}}

// phone → Mac, first message on every later connection
{"type": "hello", "id": "1", "protocol": 1, "device_id": "<uuid>", "token": "<token>", "app_version": "1.0.0"}
// Mac → phone
{"type": "result", "id": "1", "ok": true, "data": {"mac": {"id": "…", "name": "…"}, "protocol": 1}}
```

### Results and errors

```jsonc
{"type": "result", "id": "7", "ok": true, "data": { … }}
{"type": "result", "id": "7", "ok": false, "error": {"code": "busy", "message": "Hench is already working on a task"}}
```

Error codes: `unauthorized`, `pairing_expired`, `invalid_request`, `not_found`, `busy`, `planner_unavailable`
(the `claude` CLI is missing or signed out), `permission_missing` (the Mac lacks a macOS permission Hench needs),
`internal`. `message` is a sentence fit to show the user.

### Requests (phone → Mac)

| `type` | Fields | `data` in the result |
|---|---|---|
| `status` | | `Status` |
| `message.send` | `text`, `thread_id?` (omit for the main thread), `images?` (ids of photos already uploaded, up to 10; `text` may then be empty) | `{"thread_id", "event_id", "task_id"?}` (below); `invalid_request` when a photo it names isn't on the Mac |
| `image.upload` | `image_id` (the phone's UUID), `data` (a JPEG, base64, at most 1 MB) | `{"image_id", "width", "height"}`. A photo goes up on its own before the message that carries it, so each request stays small enough for the local network and iCloud. Saved as `~/Hench/photos/<id>.jpg`; the same id again keeps the first |
| `image.get` | `image_id` | `{"image_id", "data"}`: a photo for a phone that doesn't have it (another phone, or after a reinstall); `not_found` when it's gone |
| `threads.list` | `limit?` (default 50) | `{"threads": [ThreadSummary]}`: the main thread first, then side threads, newest first |
| `thread.get` | `thread_id` | `Thread` |
| `thread.branch` | `thread_id`, `event_id` (a `user` or `assistant` event) | `{"thread": ThreadSummary}`: a new side thread from that message |
| `thread.delete` | `thread_id` (a side thread; the main thread can't be deleted) | `{}` |
| `tasks.list` | `limit?` (default 50) | `{"tasks": [TaskSummary]}`: Hench's work on the Mac, across threads, newest first |
| `task.stop` | `task_id` | `{}` |
| `approval.respond` | `approval_id`, `decision`: `"approve"` or `"deny"` | `{}`; `not_found` when it was already decided or expired |
| `sign_in.respond` | `sign_in_id`, `attempt` (the event's), and the fields it asks for: `username?`, `password?`, `code?` | `{}`; `not_found` when it isn't waiting for that answer (over, expired, already sent), `invalid_request` when a field is missing. See Signing in from the iPhone |
| `sign_in.cancel` | `sign_in_id` | `{}`; `not_found` when it isn't waiting |
| `live.watch` | `task_id?` | `{}`; frames follow (below) |
| `live.unwatch` | | `{}` |
| `ping` | | `{"at"}` |
| `device.unpair` | | `{}`; the Mac forgets this iPhone (its token stops working) and closes the connection |
| `action.result` | `id` (the `action`'s), `ok`, `data` or `error` | `{}`; `not_found` when the Mac no longer waits for it. The answer to an `action` push (`hench-device.md`) |

### Conversation

There is one **main thread** (`id: "main"`, always there): the conversation with Hench. A **side thread** starts from
one message of another thread (`thread.branch`) and carries that message as its first event (`kind: "branch"`); it
is for following one thing up without crowding the main thread.

`message.send` adds the user's message to a thread at once (a `user` event) and returns its `event_id`. Hench answers
every message with a **task**: one turn of Hench's, marked by a `task` event (`running`, then `done`, `failed`,
`stopped` or `waiting`), with the `assistant` text it writes and the `step`s it takes on the Mac, all carrying the task's
`task_id`. Most tasks are only words: no steps. A task with steps is **work on the Mac**, which the phone shows as
such and `tasks.list` lists. Searching the web (steps with `tool` `web_search` or `web_fetch`), setting follow-ups
(`follow_up`: "Reminder set for Friday 9:00") and remembering (`memory` events) are not work on the Mac. Work in
Hench's own browser (`web_open`, `web_click` and the other `web_*` tools) is: its steps have the app "Hench’s browser".

Hench also texts first: an `assistant` event with no `task_id` in the main thread is a message Hench sent on its own
(an email that needs them, a reminder they asked for), and through iCloud it also comes as a notification. Hench
decides what to send in turns of its own, in a hidden thread that phones never see: it is not in `threads.list` or
`tasks.list`, `thread.get` answers `not_found`, and none of its events are sent. See `hench-proactive.md`.

The Mac does one task at a time. A message sent while Hench is busy waits: its `user` event has `queued: true` until
its task starts, when it is sent again with `queued: false` and the `task_id` (the result of `message.send` then has
no `task_id`). Messages waiting in the same thread are answered together, in one task, in the order they were sent.
`task.stop` stops the running task; messages still waiting are answered after it. A turn of Hench's own never makes
the person wait: `status` shows Hench free while it runs, and a message sent then stops it and is answered as soon as
it has (the result has no `task_id`).

### When the computer is locked

Each turn tells Claude whether the computer is locked (`[Their computer is locked right now: …]` or `[Their computer is
unlocked.]`, after the time), and Claude is told to prefer what needs no screen, always: email, calendars, reminders,
contacts, files, Hench's browser (`web_*`), opening apps and links, web search and fetch. While the screen is locked,
tools that need it (windows, observe, act, screenshot, clicks, typing: `needsScreen` in Hench SDK) fail at once with
`screen_locked`, and those calls are kept out of the steps.

When part of a task can only be done in a window, Claude does the rest, then calls `wait_for_unlock` with what's left
(`task`, in its own words) and ends its turn. The task's event becomes `waiting` (no `ended_at`), and Hench texts the
person once, in the main thread, as its own message (no `task_id`, so through iCloud it also comes as a notification):
"Your computer's locked, so I'll do this as soon as it's unlocked." No Claude call is made while it waits, and Hench is
free: other messages are answered as usual. When the screen unlocks (`com.apple.screenIsUnlocked`, with the session's
`CGSSessionScreenIsLocked` read again) and has stayed unlocked for 2 seconds, Hench starts a turn in the same thread and
Claude session, as the **same task** (back to `running`), telling Claude it's unlocked and what was waiting; the
result is the task's last words, as for any task. If the screen locks again before that turn is done, the work waits
again without another text. `task.stop` on a waiting task stops it (`stopped`), and the phone's Stop shows for it.

### Which browser

Which browser Hench uses for websites is kept in the app's preference `WebBrowserChoice`: `auto` (Hench decides, the
default), `hench` (Hench's browser: works while the computer is locked, and they sign in from their iPhone) or `theirs`
(their default browser, in its window: already signed in, but only while the computer is unlocked). Each message says
which, with their default browser's name: `[Browser for websites: yours to pick for each task. Their own is Google
Chrome.]`. Deciding, Claude uses Hench's browser, which never shows anything, for whatever it does on a site, signing
in included ("log in to GitHub" is a sign-in from their iPhone), and their own only when they ask for it, want a page
open to look at themselves, or a sign-in can't be done from the iPhone (no iPhone answers, or a passkey). It doesn't
ask which. An "always use …" is kept with `choose_browser`. Settings › Websites shows the choice and changes it (`ask`,
kept from when Claude asked the first time, reads as `auto` and is cleared at launch). With `theirs` while the
computer is locked, Claude uses Hench's browser for a site that needs no sign-in, and waits for an unlock otherwise.

Their own browser never comes forward: `browser_open_tab` opens a tab behind the one they're on, and `open_url` for a
web page does the same in a running Safari or Chrome that Hench may already script (otherwise it opens the link as
any app would, without asking for Automation, whose prompt would come forward instead).

A wait is kept with its thread (`unlock_waits` in the thread's file, never sent to phones), so it outlives a restart:
if the screen is unlocked when Hench starts, the work starts once the planner is available; if it's locked, it keeps
waiting. Work that has waited a day is let go (`failed`: "Your computer stayed locked for a day, so I let this go.").

### Pushes (Mac → phone)

```jsonc
{"type": "event", "thread_id": "…", "event": Event}   // every event of every thread, as it happens
{"type": "frame", "task_id": "…", "app": "Mail", "window": "New Message", "width": 900, "height": 640,
 "format": "jpeg", "data": "<base64>", "seq": 12, "at": 1764671234000}
{"type": "status", "status": Status}                   // whenever a field of Status changes
{"type": "action", "id": "<uuid>", "name": "iphone_timer", "args": {…}}  // Hench asks this phone something (hench-device.md)
```

### Types

```ts
type Status = {
  mac: {id: string, name: string},
  version: string,                       // Hench's version
  permissions: {accessibility: boolean, screen_recording: boolean, input_monitoring: boolean},
  planner: {kind: "claude_code" | "claude_api", available: boolean, signed_in: boolean, model: string,
            detail?: string},              // why it is unavailable, in a sentence
  busy: boolean,
  running_task?: {task_id: string, thread_id: string},
  queued: number,                        // messages waiting for their turn, across threads
}

type ThreadSummary = {id: string, title: string, created_at: number, updated_at: number,
                      status: "idle" | "running" | "failed", preview: string,
                      kind: "main" | "side",
                      parent?: {thread_id: string, event_id: string}}   // where a side thread branched from
type Thread = ThreadSummary & {events: Event[]}

// Work on the Mac: a task that took at least one step.
type TaskSummary = {task_id: string, thread_id: string, title: string,   // the message it answered
                    status: "running" | "waiting" | "done" | "failed" | "stopped", started_at: number, ended_at?: number,
                    step_count: number, apps: string[]}                   // apps it worked in, in order

// An event with an `id` already seen replaces the earlier one (steps, approvals, tasks and streamed text are
// sent again as they change). `seq` increases with every send within a thread, updates included.
type Event = {id: string, seq: number, at: number, task_id?: string} & (
  | {kind: "user", text: string, queued?: boolean,               // queued: waiting for Hench to be free
     images?: {id: string, width: number, height: number}[]}     // photos sent with it (image.get fetches one)
  | {kind: "branch", from: {thread_id: string, event_id: string},  // a side thread's first event:
     role: "user" | "assistant", text: string}                    //   the message it branched from
  | {kind: "assistant", text: string, streaming: boolean}      // the planner's words to the user; text so far
  | {kind: "step", tool: string, title: string, detail?: string,
     app?: {name: string, bundle_id?: string, pid?: number}, window_id?: number,
     status: "running" | "done" | "changed" | "failed", error?: string, elapsed_ms?: number}
  | {kind: "memory", tool: string, title: string,               // Hench saved to its memory: a quiet line,
     detail?: string, status: "running" | "done" | "failed"}    //   not Mac work; detail is the file's name
  | {kind: "approval", approval_id: string, title: string, detail?: string,
     risks: ("send" | "purchase" | "delete" | "close")[], app?: {name: string, bundle_id?: string},
     status: "pending" | "approved" | "denied" | "expired", expires_at: number,
     image?: string}                                             // small JPEG of the window, base64
  | {kind: "sign_in", sign_in_id: string, site: string,          // Hench asks them to sign in to a site
     title: string, detail?: string,                             //   "Sign in to github.com"; detail: why
     fields: ("username" | "password" | "code")[], attempt: number,
     status: "pending" | "signing_in" | "signed_in" | "sent" | "failed" | "cancelled" | "expired",
     note?: string, expires_at: number}                          // note: "Didn't work, try again"
  | {kind: "task", status: "running" | "waiting" | "done" | "failed" | "stopped",  // waiting: for an unlock
     summary?: string, error?: string, started_at: number, ended_at?: number}
  | {kind: "card", card: Card, text: string}                    // details shown as a component (Cards, below); text says it in words
  | {kind: "notice", level: "info" | "warning" | "error", text: string,
     action?: {kind: "open_settings_on_mac", pane: "accessibility" | "screen_recording" | "automation"}}
)
```

A step that failed in a task that still ended `done` was worked around: Hench found another way. The phone shows it
as such, not as a failure.

Notices about the Mac (Accessibility missing) are sent only when a task first does work on the Mac that needs it,
never for a task that is only words. A locked screen isn't a notice: see "When the computer is locked".

Step titles are plain sentences a person reads at a glance: "Opening Mail", "Clicking “Send”", "Typing in
“Subject”", "Reading Safari's page", "Running File › Save". Reading steps (observe, windows, apps) of the same app
in a row are folded into one "Looking at Mail" step.

## Signing in from the iPhone

When a page in Hench's browser (hench-sdk.md) needs the person to sign in, `web_read` says so (`sign_in`) and the
planner calls `request_sign_in` with a reason ("To check your GitHub notifications"). Hench reads the sign-in form on
the page (its host, and whether it has a username, a password or a one-time code field, through `BrowserSignIn`, the
`SignInFilling` over `HenchBrowser`) and asks in the conversation with a `sign_in` event: "Sign in to
github.com", the reason, and the fields. The planner's call waits for the answer, as an approval does, costing no
planner turns. It ends after **5 minutes** (`expired`), when the person cancels, or when the task is stopped or ends
(`cancelled`).

The phone shows a card with native fields that iOS AutoFill fills from Apple Passwords (content types `username`,
`password`, `oneTimeCode`), and Sign In and Cancel. Sign In sends `sign_in.respond` with the values and the event's
`attempt`. The Mac types them into the page and submits it, then reads the page again:

| The page after | `status` | The planner hears |
|---|---|---|
| no sign-in form | `signed_in` | "Signed in to github.com." |
| another form (a code, the password on its own page) | `sent` | that the site asks for more: it calls `request_sign_in` again, and the new card asks only for that (one `code` field: "Enter the code for github.com") |
| the same form again | `pending`, `note` "Didn't work, try again", `attempt` + 1 | nothing yet: the person tries again, up to 3 times (`failed` after) |

The planner never sees what the person enters, only how it ended (`{signed_in, site, message}`). A site that offers
only a passkey has no form to fill: the call says so, and Hench tells them it can't be done from the phone. Signing in
is offered only while a task of the person's runs (the card needs a conversation), and only when this Mac has a
browser to sign in to: without one the tool isn't offered. Hench's browser needs no screen, so it works while the
computer is locked. Signing in on the computer itself (Window › Hench's Browser) is the fallback, only when no phone
can answer or the site needs a passkey.

What the person enters is never kept. It travels only in `sign_in.respond`: on the local network inside the TLS
socket, and through iCloud only in an encrypted field of a `Command` that the Mac deletes as soon as it reads it
(hench-cloud.md). The Mac holds it in memory only while it fills the page. It is in no event, thread, notification,
log, ledger, tool result or planner transcript. An answer must name the waiting request and its `attempt`: a
repeated, old or late answer is refused with `not_found`. On the Mac, the step that asked reads "Waiting for you to
sign in to github.com on your iPhone", then "Signed in to github.com".

## Live view

After `live.watch`, while a task runs, the Mac sends `frame`s of the window the task last acted on, wherever it is
(behind other windows, or parked out of sight): JPEG, at most **900 points** on the long side, quality 0.6, at most
**3 per second**, and only when the picture changed. One frame is sent at once on `live.watch`. When no task runs,
nothing is sent. Frames need Screen Recording; without it the Mac sends a `notice` instead. While the task works in
Hench's own browser, the frames are its page (`app` "Hench’s browser", `window` the page's title), which needs neither
Screen Recording nor an unlocked screen; the Mac's "What Hench did" window shows the same picture.

## The planner

The Mac thinks with Claude through a **harness** (`PlannerHarness`): the coordinator gives it a turn (the message,
Hench's instructions, the thread's planner session) and reads back updates (text, tool calls and results). There are
two, and the phone sees which in `status.planner.kind`. Both give Claude the same Hench SDK tools, through the same
socket, so every action passes the same policy, approvals and ledger.

### Claude API (`claude_api`): the shipping harness

Hench's own agent loop on the Messages API (`ClaudeAPIHarness`). Each turn streams one or more requests: the model
(`claude-opus-5-5`, effort `medium`), Hench's instructions as the system prompt, Hench SDK's tools (listed from the
host's MCP socket, the same allowed set as below) plus Anthropic's web search and web fetch, adaptive thinking with
`display: "updates"` (Claude's progress notes between tool calls stream to the phone as its words), and a top-level
`cache_control`, so each request caches the conversation for the next. Hench runs the tool calls on the Mac and sends
the results back until Claude ends its turn; web search and fetch run on Anthropic's side and show as steps.

The conversation is kept on the Mac (`<Link directory>/planner-api/sessions/<session>.json`) and only appended to:
Claude's thinking blocks go back unchanged, a turn stopped mid-tool still answers every tool call, and a refused turn
is left out. When a conversation's last request read more than 160K tokens, Claude summarizes it (as one more turn of
the same conversation, read from the cache) and the next turn starts from that summary. Failures before anything
was shown (overloaded, rate limits, network) are retried with backoff. Where the requests go and how they are signed
is the endpoint's: the person's own Anthropic API key, sent straight to Anthropic. Hench has no backend, so no server
of ours ever sees a request. The app uses this harness when a key is saved
(`Hench.app/Contents/MacOS/Hench claude-key set`, the key on standard input, kept in the Keychain for Hench alone;
restart Hench after), and Claude Code otherwise.

### Claude Code (`claude_code`): for development

The user's own **Claude Code** (`claude` CLI), signed in by the user through Claude Code's own login; Hench never
sees or stores Claude credentials. Anthropic's terms keep a Claude subscription to the person's own use, so this is
for development and personal use, not the shipping app. Each task runs it headless:

```
claude -p --output-format stream-json --verbose --include-partial-messages \
  --model claude-opus-5-5 --tools WebSearch --mcp-config '<hench server>' --setting-sources "" \
  --system-prompt '<Hench instructions>' \
  --permission-mode default --permission-prompt-tool mcp__hench__connector_gate \
  --allowedTools <the Hench and Gmail tools it may use> --disallowedTools <the rest> \
  (--session-id | --resume) <the thread's Claude session>
```

with the request on standard input and a private working directory (`~/Library/Application Support/Hench/Link/planner`).
Its tools are Hench SDK's (`mcp__hench__*`, served by `Hench.app/Contents/MacOS/Hench mcp`), so every action passes
Hench's policy, approvals, ledger and audit log, and the connectors on the person's Claude account (below). It gets the tools that read and act through apps and the browser,
and not the ones whose effect policy cannot see (shell commands, raw scripts, page JavaScript) or that grant risks
(`session_allow_risks`). Follow-ups in a thread resume the same Claude session. Stopping a task ends its process
group; Hench's session cleanup then puts back anything parked out of sight. `--setting-sources ""` keeps the user's
own Claude Code settings and hooks out of it, and the Mac stays awake (no idle sleep) while a task runs (see "Staying
awake"). Claude Code's own login (the user's Claude subscription) pays for it, or an Anthropic API key the user saved
in Hench, passed as `ANTHROPIC_API_KEY`.

### Connectors on their Claude account

With Claude Code, the planner also gets the connectors on the person's Claude account (claude.ai), as Claude Code
brings them to anyone signed in: there's no `--strict-mcp-config`, and `--setting-sources ""` keeps the rest of their
own Claude Code setup (their MCP servers, plugins) out. Gmail is the one Hench knows (`Connectors`): Google's own Gmail
server, so searching, reading and sending go straight to Gmail, with no Mail app and no Hench backend in between. The
instructions use its tools first for anything in their Gmail (Gmail's own search syntax), and the Mail tools for other
accounts or when it isn't there. Their steps show as Gmail ("Searching your email for “flight”", "Replying to Sam").

A connector's tools run at the connector, not in Hench, so Hench's policy doesn't see them. Instead:

| Gmail tools | In a turn of theirs | In a turn of Hench's own |
|---|---|---|
| Reading (`search_threads`, `get_thread`, `get_message`, labels and drafts listed, attachments) | allowed | allowed |
| Drafts (`create_draft`, `update_draft`), labels (archiving, marking read), undoing the trash or spam | allowed | refused |
| Sending (`send_message`, `reply`, `forward`), the trash, spam, making labels | asked: the gate | refused |
| Deleting for good (`delete_draft`, `delete_label`), marking mail sensitive | refused | refused |

The gate is Claude Code's `--permission-prompt-tool`: Claude Code calls Hench SDK's `connector_gate` (never the
planner: it's disallowed for the model) with `{tool_name, input}` before any connector tool it may not use without
asking, and Hench answers `{behavior: "allow", updatedInput}` or `{behavior: "deny", message}`. A send, a purchase or a
deletion asks the person first, as Hench's own do: the approval names the connector ("Send in Gmail?") and says what
it does ("Email to Sam: “Dinner”. See you at 8"). For a connector Hench doesn't know, the risk comes from the tool's
name ("delete_page", "post_message", "create_order"); a tool that reads, or names no risk, goes ahead. A turn of
Hench's own (proactive) keeps `--permission-mode dontAsk` and no gate, so anything not allowed is refused without
asking. The Claude API harness has no connectors.

### Staying awake

`StayAwake` holds a power assertion that prevents idle system sleep (`PreventUserIdleSystemSleep`, named "Hench is
ready for your texts" in `pmset -g assertions`): while the Mac is plugged in (AC or a UPS), always, unless Settings ›
Power › "Stay awake while plugged in" (`StayAwakeWhilePluggedIn`, on by default) is off; on battery, only while a task
runs. It follows the power source (IOKit's power source notification) and lets go as soon as none of that holds. It
never prevents sleep from closing the lid, choosing Sleep or a low battery, and the display still sleeps and locks as
usual. While it's in use, a task's own process activity only keeps App Nap away (`userInitiatedAllowingIdleSystemSleep`).

### Lid closed

A closed lid sleeps a laptop whatever assertions apps hold; only `pmset -a disablesleep 1`, which needs root, keeps it
awake. Settings › Power › "Keep working with the lid closed" (`KeepWorkingWithLidClosed`, off by default) does that
through a helper:

- **The helper** is the app's own binary run as root by launchd (`Hench --lid-helper`, `LidHelper.swift`), from
  `Contents/Library/LaunchDaemons/com.getaero.app.lid.plist`. Turning the setting on registers it with
  `SMAppService.daemon`; the person allows it once in System Settings › General › Login Items (Allow in the
  Background), which Hench opens for them. Turning the setting off only lets the computer sleep; the helper stays
  allowed.
- **What it does**, over XPC on the Mach service `com.getaero.app.lid`: `hold` (sleep off), `checkIn` and `release`
  (sleep back on). It takes no arguments, runs nothing else, and accepts only a process signed exactly like itself
  (its own designated requirement); the app checks the helper the same way. Sleep goes back on when the helper starts
  (at boot, or after a crash), when the app's connection ends (quit, crash), and when the app hasn't checked in for
  150 seconds (a hung app).
- **When** (`LidAwake`, every 45 seconds and on power changes): while the setting is on and the helper allowed;
  plugged in, always; on battery, until 20%; never while the Mac is critically hot. Then closing the lid, or choosing
  Sleep, doesn't sleep the Mac; the display still turns off and locks, so work that needs the screen waits for it to
  be unlocked as when locked.

If Hench is deleted while it holds, `sudo pmset -a disablesleep 0` turns sleep back on.

### Memory and files

Hench's memory and files are plain files on the Mac, in a folder the user can open: `~/Hench/`.

```
~/Hench/
  README.md          what this folder is
  memory/
    MEMORY.md        the index: one line per memory file, what it holds
    me.md            who the user is: name, work, people, how they write, what they like
    …                one file per topic, as Hench sees fit (people/sam.md, travel.md, ongoing.md)
  files/             anything Hench saves for the user
  context/           what Hench reads from the Mac and keeps current (see Context): rebuilt from the Mac
    facts.json       every fact, with where it came from and when it was confirmed
    changes.jsonl    what was added, changed or removed, and when
```

Hench's instructions (the system prompt) are the same from turn to turn, so the conversation stays cached. What
changes comes with each message, in brackets ahead of it: the time, and `MEMORY.md` and `me.md` when the session
hasn't seen them as they are now (its first turn, after they change, and every 20 turns). Hench reads the other files
when a message touches them, and writes what it learns that will matter later (a fact, a preference, how something
is done, what is ongoing), with Hench SDK's file tools. Those calls are not steps: a write is one `memory` event, a
read is nothing. Being plain files, the memory outlives any one planner: a different harness, or a local model,
reads the same folder.

### Context

Hench's edge is the Mac itself: it reads what's there ahead of time, keeps it current, and every message knows it.
`ContextKeeper` (the app only) reads each source when it's due and as soon as it changes:

| Source | What | When |
| --- | --- | --- |
| `calendar` | every event from a week back to a month ahead: title, times, place, calendar, notes, repeating | 5 min, and 3 s after Calendar changes |
| `reminders` | open reminders: title, due, list, priority, notes | 5 min, and when they change |
| `contacts` | everyone: names, nickname, company, job, emails, phones, birthday, relations ("mother: …"), cities, and which card is the user's | 30 min, and when Contacts changes |
| `recent` | files in the home folder opened in the last 2 weeks (not Library, hidden or build folders), apps used in the last month (Spotlight) | 10 min |
| `messages` | conversations with texts in the last 30 days: who (named from Contacts), who wrote last, the last 6 texts | 2 min |
| `mail` | Apple Mail's inboxes and sent mail over the last 14 days, from its Envelope Index: sender, subject, read, flagged, first lines | 3 min |
| `notes` | notes edited in the last 60 days: title, folder, first lines | 15 min |
| `browsing` | pages visited in the last 3 days in Safari and every Chromium browser profile (Chrome, Arc, Brave, Edge, Chromium, Vivaldi) | 5 min |

Calendar, reminders and contacts need their own permissions (Settings › Permissions asks for them); Messages, Mail,
Notes and browsing need Full Disk Access, which only System Settings grants (macOS guards Safari's and Chrome's,
Brave's and Edge's profiles alike; with none readable, browsing counts as not allowed). Checking never shows a prompt, and Notes is
read only with Full Disk Access (otherwise macOS would ask about another app's data). A source the user hasn't allowed
is skipped and named in the block as one Hench can't see yet. Spotlight hides files in Desktop and Documents from an
app without access to them, so recent files there need that access too. The apps' databases are opened read-only
(`SQLiteReader`); a Chromium browser keeps its history locked while it runs, so that is read from a copy, which is
deleted after. The store holds texts and mail, so `~/Hench/context` is readable only by the user (0700, files 0600).

Stale correction: each read reports everything its source holds in a range (`ContextScope`), and `ContextStore`
reconciles it with what's stored. Each fact keeps its source, when it was first seen, when it was last confirmed and
when it last changed. A new one is `added`; one that differs is updated and logged as `changed` with what it was
before; one the source no longer has, inside the range it read, is `gone` (cancelled, deleted, done); one that
reappears is `back`. An event that's over becomes `past` without being logged (time passing isn't news), and reads of
what's been opened, texts, mail, notes and pages aren't logged at all (quiet: the block shows the latest, and what
falls out of the window read is forgotten rather than gone). Gone and past facts are kept 60 days, then dropped.
`facts.json` is rewritten when something changes, and at least every 10 minutes for confirmations.

Each message to the planner carries `[What's going on, from their Mac at 10:00 …]`, made from the store without
waiting on a read: the app and window in front (while unlocked), today's events, the next 7 days (one-offs first),
reminders due within 2 days or overdue, birthdays in the next 2 weeks, texts of the last 3 days (who wrote last, and
their last text), unread inbox mail of the last 3 days, pages of the last 12 hours, files, notes and apps opened
lately, and what changed
since that thread's last message (`context_seen_at`). `recall` searches it all: words match the start of words in a
title or detail (so "acme" finds priya@acme.com and "me" the user's own card), four or more digits match a phone
number however it's written; `kind`, `from`/`to`, `include_old` and `changed_since` narrow or widen it.

Memory and context split the work. The Mac's data stays in the store, re-read and current; memory holds what the Mac
can't know (what the user said, preferences, who people are to them, plans). When the two disagree, the planner goes
by what Hench read and fixes the memory file, unless the memory is something the user told it.

Hench writes like a good concierge texting a guest it knows well: warm, short, plain, in the active voice ("I've booked
it"), with no preamble and no butler talk, and it offers the obvious next step when there is one. It works on the Mac
only when a message needs it, says in a few words what it is about to do, and reports the result. When it acts for the
user (a reply, a booking), it does it as the user would, in their voice.

## Cards

Some answers read best as a component rather than words: a flight, the weather, a place, an event. The planner shows
one with the `show_card` operation (up to 6 a turn), filling a ready-made card the phone draws natively, then replies
with only what the card doesn't say. The Mac checks each card and keeps only the fields of its kind (`LinkCard`): a
card missing what it needs (a flight's number or airline and both airports' codes; a place's name) is refused, so the planner
hears why. Text is trimmed short, ratings kept to 0-5, and links only `https`, `http` or `maps`. The call becomes a
`card` event where it happened in the turn (no step), with `text`, the card in words, for previews, notifications
and phones that don't draw that kind.

    Card = {kind: "flight", number?, airline?, date?, status?, delay_minutes?, duration?, stops?, price?, seat?, confirmation?, aircraft?, note?,
            from: {code, city?, time?, date?, terminal?, gate?}, to: {code, city?, time?, date?, terminal?, gate?}}
         | {kind: "weather", place, day?, now?, condition, high?, low?, feels_like?, note?,   // now, or a forecast (high)
            hourly?: {time, temp, condition?}[]}
         | {kind: "place", name, category?, address?, rating?, reviews?, price?, hours?, distance?, phone?, url?, maps_url?, note?}
         | {kind: "event", title, date, time?, location?, address?, url?, note?}

Every value is display text, written as the person would say it ("9:40 AM", "18°", "$$"), except `rating`,
`reviews` and `delay_minutes`, which are numbers.

## Approvals

An action that would send, purchase, delete or close (judged by what it triggers: the control's label, the menu
item, the key chord) is not refused in the Hench app: it waits for the user. Allowing a purchase or a deletion asks them to prove it's them first: Face ID (or the passcode) on the iPhone, Touch ID (or the password) on the Mac. Hench asks on the Mac and on every
connected phone (an `approval` event), and the first answer wins. On the Mac it asks once: in Hench's window, with the
work that asks, while that window is in front showing it, and otherwise in a floating panel that takes no focus (the
panel asks for every Hench SDK caller, too). The planner can never answer. An approval unanswered after **5 minutes**
expires and the action is refused.

On the phone the `approval` event reads as a question about what will happen, not about the mechanism:

| Field | Example |
|---|---|
| `title` | "Send in Mail?" ("Buy in Safari?", "Delete in Finder?", "Close in Pages?") |
| `detail` | "Clicks “Send” in “Re: dinner Friday”" |
| `risks` | `["send"]` |
| `image` | the window as it is now, at most 480 points on the long side |
