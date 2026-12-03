# Aero Link: the iPhone app and the Mac

Aero Link is how the Aero iPhone app talks to the Mac that hosts Aero. Aero is the user's personal agent: they text
it, as they would a person, in one ongoing conversation. It answers, remembers and acts for them with what it has
access to: the web, their email, and their computer. When a message needs something done on the computer, Aero does it
through Aero SDK, in the user's own apps and browser, where the user is already signed in; the phone can show that work
(each step, and a live picture), and asks the user to approve anything risky. The Mac is also Aero's host: it holds
the conversation, the memory and the files, because it has the room. In the app, the computer is something Aero can
use, not where Aero is.

```
iPhone (Expo app)  ── TLS, pinned ──►  Aero.app on the Mac
                                        ├─ Link server (this protocol)
                                        ├─ Planner: Claude, through a harness (Claude Code, or the Claude API)
                                        │     └─ MCP ──► Aero SDK (the actions, policy, approvals, ledger)
                                        └─ Live view: ScreenCaptureKit frames of the target window
```

This document is the contract between the Mac (`Sources/AeroLink`, started by the Aero app) and the iPhone app
(`Mobile/`).
Both sides follow it exactly; a change to it changes both.

## Transport and security

- The Mac listens on TCP port **47800** (the next free port up to 47809 if it is taken) on every interface, and
  speaks **WebSocket over TLS** (TLS 1.2 minimum, 1.3 preferred) at path `/v1`. Text frames only; each frame is one
  JSON object.
- The Mac's TLS identity is a **self-signed ECDSA P-256 certificate**, made once and kept in the login keychain
  (label `Aero Link`). Its **fingerprint** is the SHA-256 of the certificate's DER, encoded base64url without
  padding. The phone **pins** it: a connection whose leaf certificate has another fingerprint is dropped before
  anything is sent. No certificate authority is involved, and no other certificate is accepted.
- The phone tries the addresses the QR code listed, in order, and remembers the last one that worked. The first is
  the Mac's Bonjour host name (`name.local`), which follows the Mac when its IP address changes. Away from home it
  reaches the Mac at any listed address that is reachable, for example a Tailscale address.
- When the Mac has a **relay** configured, the phone can also reach it from any network through the relay, a small
  Cloudflare Worker the Mac keeps a connection open to. The phone and the Mac then encrypt everything end to end
  (Noise NK, with the Mac's key from the QR code), and this protocol runs unchanged inside. The relay, the handshake
  and how the phone chooses between the two are in `aero-relay.md`.
- Away from the Mac's network, the phone can also reach it through the person's own iCloud: the same requests and
  pushes, as CloudKit records (`aero-cloud.md`).

## Pairing

1. On the Mac, **Aero › Pair iPhone…** shows a QR code (and Copy Link, for the Simulator) for

   ```
   aero://pair?v=1&id=<mac id>&n=<mac name>&h=<host>,<host>…&p=<port>&fp=<fingerprint>&c=<pairing code>
                 [&k=<Mac's relay key>&r=<relay URL>]
   ```

   Values are percent-encoded. `h` lists every address worth trying, best first: the Bonjour host name
   (`name.local`), the LAN IPv4 addresses, then any Tailscale (`100.64.0.0/10`) address. The **pairing code** is
   128 random bits, base64url, valid for **5 minutes** and **one use**. The Mac ID is a UUID made once per Mac.
   `k` and `r` are there only when the Mac has a relay (`aero-relay.md`); the phone uses them only together.
2. The phone scans it, connects to the first host that completes TLS with the pinned fingerprint, and sends
   `pair` (below). The Mac checks the code, makes a **device token** (256 random bits, base64url), stores only its
   SHA-256, and answers `paired` with the token. The phone keeps the Mac's record and the token in the iOS Keychain
   (`expo-secure-store`). The connection is now authenticated.
3. Every later connection starts with `hello`, carrying the device ID and token.
4. The Mac lists paired devices and can revoke one; revoking closes its connections at once. Pairing and every
   connection are recorded in the audit log, with the device name as the caller.

Until a connection is authenticated, the Mac accepts only `pair` or `hello`, as the first message, within 10
seconds; anything else closes it with `unauthorized`. Five failed attempts from one address in a minute block that
address for a minute.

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

When the Mac has a relay, both results also carry
`"relay": {"url": "<relay URL>", "key": "<Mac's relay key>", "credential": "<device credential>"}`, which the phone
keeps for its next connection through the relay (`aero-relay.md`).

### Results and errors

```jsonc
{"type": "result", "id": "7", "ok": true, "data": { … }}
{"type": "result", "id": "7", "ok": false, "error": {"code": "busy", "message": "Aero is already working on a task"}}
```

Error codes: `unauthorized`, `pairing_expired`, `invalid_request`, `not_found`, `busy`, `planner_unavailable`
(the `claude` CLI is missing or signed out), `permission_missing` (the Mac lacks a macOS permission Aero needs),
`internal`. `message` is a sentence fit to show the user.

### Requests (phone → Mac)

| `type` | Fields | `data` in the result |
|---|---|---|
| `status` | | `Status` |
| `message.send` | `text`, `thread_id?` (omit for the main thread) | `{"thread_id", "event_id", "task_id"?}` (below) |
| `threads.list` | `limit?` (default 50) | `{"threads": [ThreadSummary]}`: the main thread first, then side threads, newest first |
| `thread.get` | `thread_id` | `Thread` |
| `thread.branch` | `thread_id`, `event_id` (a `user` or `assistant` event) | `{"thread": ThreadSummary}`: a new side thread from that message |
| `thread.delete` | `thread_id` (a side thread; the main thread can't be deleted) | `{}` |
| `tasks.list` | `limit?` (default 50) | `{"tasks": [TaskSummary]}`: Aero's work on the Mac, across threads, newest first |
| `task.stop` | `task_id` | `{}` |
| `approval.respond` | `approval_id`, `decision`: `"approve"` or `"deny"` | `{}`; `not_found` when it was already decided or expired |
| `live.watch` | `task_id?` | `{}`; frames follow (below) |
| `live.unwatch` | | `{}` |
| `ping` | | `{"at"}` |
| `device.unpair` | | `{}`; the Mac forgets this iPhone (its token stops working) and closes the connection |
| `action.result` | `id` (the `action`'s), `ok`, `data` or `error` | `{}`; `not_found` when the Mac no longer waits for it. The answer to an `action` push (`aero-device.md`) |

### Conversation

There is one **main thread** (`id: "main"`, always there): the conversation with Aero. A **side thread** starts from
one message of another thread (`thread.branch`) and carries that message as its first event (`kind: "branch"`); it
is for following one thing up without crowding the main thread.

`message.send` adds the user's message to a thread at once (a `user` event) and returns its `event_id`. Aero answers
every message with a **task**: one turn of Aero's, marked by a `task` event (`running`, then `done`, `failed` or
`stopped`), with the `assistant` text it writes and the `step`s it takes on the Mac, all carrying the task's
`task_id`. Most tasks are only words: no steps. A task with steps is **work on the Mac**, which the phone shows as
such and `tasks.list` lists. Searching the web (steps with `tool` `web_search` or `web_fetch`), setting follow-ups
(`follow_up`: "Reminder set for Friday 9:00") and remembering (`memory` events) are not work on the Mac.

Aero also texts first: an `assistant` event with no `task_id` in the main thread is a message Aero sent on its own
(an email that needs them, a reminder they asked for), and through iCloud it also comes as a notification. Aero
decides what to send in turns of its own, in a hidden thread that phones never see: it is not in `threads.list` or
`tasks.list`, `thread.get` answers `not_found`, and none of its events are sent. See `aero-proactive.md`.

The Mac does one task at a time. A message sent while Aero is busy waits: its `user` event has `queued: true` until
its task starts, when it is sent again with `queued: false` and the `task_id` (the result of `message.send` then has
no `task_id`). Messages waiting in the same thread are answered together, in one task, in the order they were sent.
`task.stop` stops the running task; messages still waiting are answered after it. A turn of Aero's own never makes
the person wait: `status` shows Aero free while it runs, and a message sent then stops it and is answered as soon as
it has (the result has no `task_id`).

### Pushes (Mac → phone)

```jsonc
{"type": "event", "thread_id": "…", "event": Event}   // every event of every thread, as it happens
{"type": "frame", "task_id": "…", "app": "Mail", "window": "New Message", "width": 900, "height": 640,
 "format": "jpeg", "data": "<base64>", "seq": 12, "at": 1764671234000}
{"type": "status", "status": Status}                   // whenever a field of Status changes
{"type": "action", "id": "<uuid>", "name": "iphone_timer", "args": {…}}  // Aero asks this phone something (aero-device.md)
```

### Types

```ts
type Status = {
  mac: {id: string, name: string},
  version: string,                       // Aero's version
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
                    status: "running" | "done" | "failed" | "stopped", started_at: number, ended_at?: number,
                    step_count: number, apps: string[]}                   // apps it worked in, in order

// An event with an `id` already seen replaces the earlier one (steps, approvals, tasks and streamed text are
// sent again as they change). `seq` increases with every send within a thread, updates included.
type Event = {id: string, seq: number, at: number, task_id?: string} & (
  | {kind: "user", text: string, queued?: boolean}               // queued: waiting for Aero to be free
  | {kind: "branch", from: {thread_id: string, event_id: string},  // a side thread's first event:
     role: "user" | "assistant", text: string}                    //   the message it branched from
  | {kind: "assistant", text: string, streaming: boolean}      // the planner's words to the user; text so far
  | {kind: "step", tool: string, title: string, detail?: string,
     app?: {name: string, bundle_id?: string, pid?: number}, window_id?: number,
     status: "running" | "done" | "changed" | "failed", error?: string, elapsed_ms?: number}
  | {kind: "memory", tool: string, title: string,               // Aero saved to its memory: a quiet line,
     detail?: string, status: "running" | "done" | "failed"}    //   not Mac work; detail is the file's name
  | {kind: "approval", approval_id: string, title: string, detail?: string,
     risks: ("send" | "purchase" | "delete" | "close")[], app?: {name: string, bundle_id?: string},
     status: "pending" | "approved" | "denied" | "expired", expires_at: number,
     image?: string}                                             // small JPEG of the window, base64
  | {kind: "task", status: "running" | "done" | "failed" | "stopped", summary?: string, error?: string,
     started_at: number, ended_at?: number}
  | {kind: "notice", level: "info" | "warning" | "error", text: string,
     action?: {kind: "open_settings_on_mac", pane: "accessibility" | "screen_recording" | "automation"}}
)
```

A step that failed in a task that still ended `done` was worked around: Aero found another way. The phone shows it
as such, not as a failure.

Notices about the Mac (Accessibility missing, the screen locked) are sent only when a task first does work on the
Mac that needs it, never for a task that is only words.

Step titles are plain sentences a person reads at a glance: "Opening Mail", "Clicking “Send”", "Typing in
“Subject”", "Reading Safari's page", "Running File › Save". Reading steps (observe, windows, apps) of the same app
in a row are folded into one "Looking at Mail" step.

## Live view

After `live.watch`, while a task runs, the Mac sends `frame`s of the window the task last acted on, wherever it is
(behind other windows, or parked out of sight): JPEG, at most **900 points** on the long side, quality 0.6, at most
**3 per second**, and only when the picture changed. One frame is sent at once on `live.watch`. When no task runs,
nothing is sent. Frames need Screen Recording; without it the Mac sends a `notice` instead.

## The planner

The Mac thinks with Claude through a **harness** (`PlannerHarness`): the coordinator gives it a turn (the message,
Aero's instructions, the thread's planner session) and reads back updates (text, tool calls and results). There are
two, and the phone sees which in `status.planner.kind`. Both give Claude the same Aero SDK tools, through the same
socket, so every action passes the same policy, approvals and ledger.

### Claude API (`claude_api`): the shipping harness

Aero's own agent loop on the Messages API (`ClaudeAPIHarness`). Each turn streams one or more requests: the model
(`claude-opus-5-5`, effort `medium`), Aero's instructions as the system prompt, Aero SDK's tools (listed from the
host's MCP socket, the same allowed set as below) plus Anthropic's web search and web fetch, adaptive thinking with
`display: "updates"` (Claude's progress notes between tool calls stream to the phone as its words), and a top-level
`cache_control`, so each request caches the conversation for the next. Aero runs the tool calls on the Mac and sends
the results back until Claude ends its turn; web search and fetch run on Anthropic's side and show as steps.

The conversation is kept on the Mac (`<Link directory>/planner-api/sessions/<session>.json`) and only appended to:
Claude's thinking blocks go back unchanged, a turn stopped mid-tool still answers every tool call, and a refused turn
is left out. When a conversation's last request read more than 160K tokens, Claude summarizes it (as one more turn of
the same conversation, read from the cache) and the next turn starts from that summary. Failures before anything
was shown (overloaded, rate limits, network) are retried with backoff. Where the requests go and how they are signed
is the endpoint's: an Anthropic API key for development, and for the shipping app the Aero backend, which holds the
company's key and meters each subscriber. Today the app uses this harness when a key is saved
(`Aero.app/Contents/MacOS/Aero claude-key set`, the key on standard input, kept in the Keychain for Aero alone;
restart Aero after), and Claude Code otherwise.

### Claude Code (`claude_code`): for development

The user's own **Claude Code** (`claude` CLI), signed in by the user through Claude Code's own login; Aero never
sees or stores Claude credentials. Anthropic's terms keep a Claude subscription to the person's own use, so this is
for development and personal use, not the shipping app. Each task runs it headless:

```
claude -p --output-format stream-json --verbose --include-partial-messages \
  --model claude-opus-5-5 --tools "" --strict-mcp-config --mcp-config '<aero server>' \
  --permission-mode dontAsk --setting-sources "" --system-prompt '<Aero instructions>' \
  --allowedTools <the Aero tools it may use> --disallowedTools <the rest> \
  (--session-id | --resume) <the thread's Claude session>
```

with the request on standard input and a private working directory (`~/Library/Application Support/Aero/Planner`).
Its only tools are Aero SDK's (`mcp__aero__*`, served by `Aero.app/Contents/MacOS/Aero mcp`), so every action passes
Aero's policy, approvals, ledger and audit log. It gets the tools that read and act through apps and the browser,
and not the ones whose effect policy cannot see (shell commands, raw scripts, page JavaScript) or that grant risks
(`session_allow_risks`). Follow-ups in a thread resume the same Claude session. Stopping a task ends its process
group; Aero's session cleanup then puts back anything parked out of sight. `--setting-sources ""` keeps the user's
own Claude Code settings and hooks out of it, and the Mac stays awake (no idle sleep) while a task runs. Claude Code's own login (the user's
Claude subscription) pays for it, or an Anthropic API key the user saved in Aero, passed as `ANTHROPIC_API_KEY`.

### Memory and files

Aero's memory and files are plain files on the Mac, in a folder the user can open: `~/Aero/`.

```
~/Aero/
  README.md          what this folder is
  memory/
    MEMORY.md        the index: one line per memory file, what it holds
    me.md            who the user is: name, work, people, how they write, what they like
    …                one file per topic, as Aero sees fit (people/sam.md, travel.md, ongoing.md)
  files/             anything Aero saves for the user
```

Aero's instructions (the system prompt) are the same from turn to turn, so the conversation stays cached. What
changes comes with each message, in brackets ahead of it: the time, and `MEMORY.md` and `me.md` when the session
hasn't seen them as they are now (its first turn, after they change, and every 20 turns). Aero reads the other files
when a message touches them, and writes what it learns that will matter later (a fact, a preference, how something
is done, what is ongoing), with Aero SDK's file tools. Those calls are not steps: a write is one `memory` event, a
read is nothing. Being plain files, the memory outlives any one planner: a different harness, or a local model,
reads the same folder.

Aero writes like the user texting a capable friend who is them: short, plain, no preamble. It works on the Mac only
when a message needs it, says in a few words what it is about to do, and reports the result. When it acts for the
user (a reply, a booking), it does it as the user would, in their voice.

## Approvals

An action that would send, purchase, delete or close (judged by what it triggers: the control's label, the menu
item, the key chord) is not refused in the Aero app: it waits for the user. Aero shows it on the Mac (a panel that
takes no focus) and on every connected phone (an `approval` event), and the first answer wins. The planner can
never answer. An approval unanswered after **5 minutes** expires and the action is refused.

On the phone the `approval` event reads as a question about what will happen, not about the mechanism:

| Field | Example |
|---|---|
| `title` | "Send in Mail?" ("Buy in Safari?", "Delete in Finder?", "Close in Pages?") |
| `detail` | "Clicks “Send” in “Re: dinner Friday”" |
| `risks` | `["send"]` |
| `image` | the window as it is now, at most 480 points on the long side |
