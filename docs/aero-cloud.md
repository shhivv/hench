# Aero Cloud: the iPhone and the Mac through the person's own iCloud

Aero has no backend. Away from the Mac's network, the iPhone app and the Mac talk through **CloudKit, in the
person's own private iCloud database**. Every field that carries content is saved in `encryptedValues`, so it is
encrypted on the device with keys in the person's iCloud Keychain: Apple can't read it, and neither can we. Apple
also delivers the pushes, so the phone hears about a message from Aero even when the app is closed, with no push
server and no push key of ours.

On the same network the phone still connects straight to the Mac (`aero-link.md`), which is instant and carries
the live picture. Through CloudKit, messages take a second or two and the picture is a screenshot every few seconds.

This document is the contract between the Mac (`Sources/AeroLink/Cloud/`) and the iPhone app
(`Mobile/modules/aero-cloud/`, `Mobile/src/link/cloud*.ts`).

## Trust: the Apple ID is the pairing

Only devices signed in to the person's Apple ID can read or write their private database. So every iPhone signed
in to the same Apple ID, with the Aero app, can talk to every Mac signed in to it with Aero: no QR code, no
pairing code. The phone lists the Macs it finds (`Mac` records); with one Mac, it picks it.

A Mac can turn this off (Settings › iPhone › "Allow iPhones on my Apple ID"): it then ignores commands and stops
writing records, and says so in its `Mac` record.

## Container and environment

| | |
|---|---|
| Container | `iCloud.com.aero.app` (Mac `com.aero.app`, iPhone `com.aero.mobile`) |
| Database | private |
| Zone | `Aero` (one custom zone; CKSyncEngine on both sides) |
| Environment | **Production** on both. The Mac app is Developer ID-signed, which always uses Production, so the iPhone app, debug builds too, sets `com.apple.developer.icloud-container-environment` to `Production`. |

The schema (`Cloud/schema.ckdb`) is imported to Development and deployed to Production once, with
`xcrun cktool` or the CloudKit Console; Production does not create record types on first save.

## Records

All in zone `Aero`. **Plain** fields are visible to Apple (routing and ordering only, never content);
**encrypted** fields are `encryptedValues`. JSON is UTF-8 JSON in a `String` field (`Bytes` when over 64 KB).
Record names are given; `<mac>` is the Mac's id (`LinkIdentity`'s id, the same as in pairing links).

| Type | Name | Written by | Plain | Encrypted | Meaning |
|---|---|---|---|---|---|
| `Mac` | `mac.<mac>` | Mac | `seenAt` (Date) | `info` (JSON) | The Mac: `{id, name, version, status: Status, allowsPhones, lan: {hosts, port, fingerprint}}`. `status` is the `status` push's object. `seenAt` is renewed every 5 minutes while Aero runs; older than 12 minutes means the Mac is offline. |
| `Thread` | `thread.<mac>.<thread id>` | Mac | `mac`, `updatedAt` (Date) | `json` | A thread's summary, as `threads.list` gives it. Deleted with the thread. |
| `Event` | `event.<mac>.<thread id>.<event id>` | Mac | `mac`, `thread`, `seq` (Int64) | `json` | One event, as the `event` push carries it. Saved again whenever it changes (same name), so streaming text and step status coalesce. |
| `Command` | `command.<mac>.<uuid>` | iPhone | `mac`, `device`, `at` (Date) | `json` | One request: exactly the JSON the phone sends on the local network (`{"type": "message.send", "id": "...", ...}`). The Mac handles each once, in `at` order, then deletes it. |
| `Reply` | `reply.<mac>.<uuid>` | Mac | `mac`, `device` | `json` | The result for the command with the same uuid: exactly the local network's `result` message. The phone deletes it once read; the Mac deletes any older than an hour. |
| `Frame` | `frame.<mac>.<task id>` | Mac | `seq` (Int64), `at` (Date) | `meta` (JSON) | The screenshot while a phone watches a task: `frame` push fields but `jpeg` is the asset `image` (CKAsset, encrypted by CloudKit). At most one every 3 seconds; deleted when the task ends. |
| `Alert` | `alert.<mac>.<uuid>` | Mac | `mac`, `thread`, `event` | `title`, `body` | Something the person should be told now (see Notifications). Deleted after a day. |
| `Device` | `device.<device id>` | iPhone | `seenAt` (Date) | `info` (JSON) | The phone: `{id, name, model, os, app}`. Lets the Mac list the iPhones that reach it. |

`<uuid>` is lowercase. A phone's `device` id is the one it uses on the local network (from `vault.ts`).

## Requests through CloudKit

The phone keeps its one `Connection` and protocol; only the socket underneath changes. Its CloudKit socket:

- **Answers from its synced copy, at once and offline:** `hello` (with the `Mac` record's info), `status`, `ping`
  (from `seenAt`), `threads.list`, `thread.get` (from `Thread` and `Event` records), `tasks.list` (from task events).
- **Sends the rest as `Command` records** and resolves each from its `Reply`: `message.send`, `task.stop`,
  `approval.respond`, `thread.branch`, `thread.delete`, `live.watch`, `live.unwatch`, `device.unpair`,
  `device.link`. A command without a reply in 30 seconds fails with `timeout`; the outbox shows it as not delivered,
  as it does now.
- **Pushes** `event` messages as `Event` records arrive or change, `status` when the `Mac` record does, and `frame`
  when a `Frame` record does.

The Mac handles a command exactly as a request from a paired phone on the local network, as device
`icloud:<device id>`. `pair` and `hello` never come as commands.

`device.link` (new, CloudKit only): returns `{device_id, token, fingerprint, hosts, port}`, a local-network
credential for this phone, so it can connect straight to the Mac when they're on the same network without ever
scanning a QR code. The phone then prefers the local network, as now, and uses CloudKit when the Mac isn't
reachable there.

## Timing

- The Mac saves changes to CloudKit within a second (debounced 300 ms), and right away for a new message from
  Aero, an approval, or a `Reply`.
- Both sides fetch on push. The phone also fetches every 2 seconds while it is in front and a task runs, and every
  30 seconds otherwise while in front; the Mac fetches every 10 seconds as a fallback for missed pushes.
- `live.watch` lasts 45 seconds: the phone renews it every 30 while the picture is on screen.

## Notifications

The Mac writes an `Alert` for:

- Aero's reply when a task ends (its last message), and every message Aero sends on its own (proactive);
- an approval waiting for the person;
- a task that failed.

Its `title` is "Aero" (or the approval's title) and its `body` the message, trimmed to 300 characters.

The phone subscribes (`CKQuerySubscription` on `Alert`, fires on creation) with a notification that has no
content of its own, only `title` "Aero", `alertBody` "New message", `shouldSendMutableContent` and the record id.
Its notification service extension fetches the `Alert`, decrypts it and shows the real title and body (or leaves
"New message" if it can't in time). When the app is in front and showing the conversation, it shows none.

## What CloudKit can't do here

- **The live picture.** Screenshots every 3 seconds instead; live only on the same network.
- **Streaming words.** A message appears whole (or in a few pieces), like a text.
- **Reaching a Mac that is asleep.** Commands wait in iCloud; the Mac handles them when it wakes, in order.
