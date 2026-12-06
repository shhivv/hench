# Hench Cloud: the iPhone and the Mac through the person's own iCloud

Hench has no backend. Away from the Mac's network, the iPhone app and the Mac talk through **CloudKit, in the
person's own private iCloud database**. Every field that carries content is saved in `encryptedValues`, so it is
encrypted on the device with keys in the person's iCloud Keychain: Apple can't read it, and neither can we. Apple
also delivers the pushes, so the phone hears about a message from Hench even when the app is closed, with no push
server and no push key of ours.

On the same network the phone still connects straight to the Mac (`hench-link.md`), which is instant and carries
the live picture. Through CloudKit, messages take a second or two and the picture is a screenshot every few seconds.

This document is the contract between the Mac (`Sources/HenchLink/Cloud/`) and the iPhone app
(`Mobile/modules/hench-cloud/`, `Mobile/src/link/cloud*.ts`).

## Trust: the Apple ID is the pairing

Only devices signed in to the person's Apple ID can read or write their private database. So every iPhone signed
in to the same Apple ID, with the Hench app, can talk to every Mac signed in to it with Hench: no QR code, no
pairing code. The phone lists the Macs it finds (`Mac` records); with one Mac, it picks it.

A Mac can turn this off (Settings › iPhone › "Allow iPhones on my Apple ID"): it then ignores commands and stops
writing records, and says so in its `Mac` record.

## Container and environment

| | |
|---|---|
| Container | `iCloud.com.getaero.app` (Mac `com.getaero.app`, iPhone `com.gethench.app`) |
| Database | private |
| Zone | `Hench` (one custom zone; CKSyncEngine on both sides) |
| Environment | **Production** on both. The Mac app is Developer ID-signed, which always uses Production, so the iPhone app, debug builds too, sets `com.apple.developer.icloud-container-environment` to `Production`. |

The schema (`Sources/HenchLink/Cloud/schema.ckdb`) is imported to Development and deployed to Production once, with
`xcrun cktool` and the CloudKit Console (see Setting up); Production does not create record types on first save.

## Records

All in Hench's zone. **Plain** fields are visible to Apple (routing and ordering only, never content);
**encrypted** fields are `encryptedValues`. JSON is UTF-8 JSON in an encrypted `String` field, always (a schema
field has one type). A record holds at most 1 MB, so the Mac leaves an approval's `image` out of its event in the
unlikely case it would not fit.
Record names are given; `<mac>` is the Mac's id (`LinkIdentity`'s id, the same as in pairing links).

| Type | Name | Written by | Plain | Encrypted | Meaning |
|---|---|---|---|---|---|
| `Mac` | `mac.<mac>` | Mac | `seenAt` (Date) | `info` (JSON) | The Mac: `{id, name, version, status: Status, allowsPhones, lan: {hosts, port, fingerprint}}`. `status` is the `status` push's object. `seenAt` is renewed every 5 minutes while Hench runs; older than 12 minutes means the Mac is offline. |
| `Thread` | `thread.<mac>.<thread id>` | Mac | `mac`, `updatedAt` (Date) | `json` | A thread's summary, as `threads.list` gives it. Deleted with the thread. |
| `Event` | `event.<mac>.<thread id>.<event id>` | Mac | `mac`, `thread`, `seq` (Int64) | `json` | One event: the `Event` object the `event` push carries in its `event` field. Saved again whenever it changes (same name), so streaming text and step status coalesce. |
| `Command` | `command.<mac>.<uuid>` | iPhone | `mac`, `device`, `at` (Date) | `json` | One request: exactly the JSON the phone sends on the local network (`{"type": "message.send", "id": "...", ...}`). The Mac handles each once, in `at` order, then deletes it. A `sign_in.respond` (what the person entered to sign in, below) is one too: the phone keeps it only in memory, never in its outbox on disk, and takes it back when no `Reply` comes in 30 seconds; the Mac deletes it as soon as it reads it, before it uses it, and refuses it if its `at` is more than 2 minutes old. |
| `Reply` | `reply.<mac>.<uuid>` | Mac | `mac`, `device` | `json` | The result for the command with the same uuid: exactly the local network's `result` message. The phone deletes it once read; the Mac deletes any older than an hour. |
| `Frame` | `frame.<mac>.<task id>` | Mac | `seq` (Int64), `at` (Date) | `meta` (JSON) | The screenshot while a phone watches a task: the `frame` push without `data` (`type`, `task_id`, `app`, `window`, `width`, `height`, `format`, `seq`, `at`); the JPEG is the asset `image` (CKAsset, encrypted by CloudKit). At most one every 3 seconds; deleted when the task ends. |
| `Alert` | `alert.<mac>.<uuid>` | Mac | `mac`, `thread`, `event` | `title`, `body` | Something the person should be told now (see Notifications). Deleted after a day. |
| `Device` | `device.<device id>` | iPhone | `seenAt` (Date) | `info` (JSON) | The phone: `{id, name, model, os, app}`. Lets the Mac list the iPhones that reach it. |
| `Action` | `action.<mac>.<uuid>` | Mac | `mac`, `device`, `at` (Date) | `json` | Something Hench asks of that iPhone: exactly the local network's `action` push (hench-device.md). The phone answers with an `action.result` command; the Mac deletes the record once answered, or after 2 minutes. |

`<uuid>` is lowercase. A phone's `device` id is the one it uses on the local network (from `vault.ts`).

## Requests through CloudKit

The phone keeps its one `Connection` and protocol; only the socket underneath changes. Its CloudKit socket:

- **Answers from its synced copy, at once and offline:** `hello` (with the `Mac` record's info), `status`, `ping`
  (from `seenAt`), `threads.list`, `thread.get` (from `Thread` and `Event` records), `tasks.list` (from task events).
- **Sends the rest as `Command` records** and resolves each from its `Reply`: `message.send`, `task.stop`,
  `approval.respond`, `sign_in.respond`, `sign_in.cancel`, `thread.branch`, `thread.delete`, `live.watch`, `live.unwatch`, `device.unpair`,
  `device.link`, and `action.result` (the answer to an `Action` record). A command without a reply in 30 seconds fails with `timeout`; the outbox shows it as not delivered,
  as it does now.
- **Pushes** `event` messages as `Event` records arrive or change, `status` when the `Mac` record does, and `frame`
  when a `Frame` record does.

The Mac handles a command exactly as a request from a paired phone on the local network, as device
`icloud:<device id>`. `pair` and `hello` never come as commands.

`device.link` (new, CloudKit only): returns `{device_id, token, fingerprint, hosts, port}`, a local-network
credential for this phone, so it can connect straight to the Mac when they're on the same network without ever
scanning a QR code. The phone then prefers the local network, as now, and uses CloudKit when the Mac isn't
reachable there. `device_id` is the phone's own device id (the command's `device`), for its `hello`; the token
replaces any the phone had from pairing, and the Mac lists the phone among its paired iPhones under the name in its
`Device` record. `device.unpair` through CloudKit forgets that credential.

## Timing

- The Mac saves changes to CloudKit within a second (debounced 300 ms), and right away for a new message from
  Hench, an approval, or a `Reply`.
- Both sides fetch on push. The phone also fetches every 2 seconds while it is in front and a task runs, and every
  30 seconds otherwise while in front; the Mac fetches every 10 seconds as a fallback for missed pushes.
- `live.watch` lasts 45 seconds: the phone renews it every 30 while the picture is on screen.

## Notifications

The Mac writes an `Alert` for:

- Hench's reply when a task ends (its last message), and every message Hench sends on its own (proactive);
- an approval waiting for the person;
- a task that failed.

Its `title` is "Hench" (or the approval's title) and its `body` the message, trimmed to 300 characters: for an
approval its `detail`, for a failed task "Hench couldn't finish: " and the error. `thread` and `event` say where it
leads: the message, the approval, or the failed task's `task` event. A message Hench sends on its own is an
`assistant` event with no `task_id`. The turns in which Hench decides what to send on its own run in a hidden thread
that is never mirrored (see hench-proactive.md), so they bring no `Thread`, `Event` or `Alert` records.

The phone subscribes (`CKQuerySubscription` on `Alert`, fires on creation) with a notification that has no
content of its own, only `title` "Hench", `alertBody` "New message", `shouldSendMutableContent` and the record id.
Its notification service extension fetches the `Alert`, decrypts it and shows the real title and body (or leaves
"New message" if it can't in time). When the app is in front and showing the conversation, it shows none.

## Sharing to Hench

The iPhone app's share extension (`HenchShare`, `Mobile/plugins/withHenchShare.js`) takes a link, text or up to 10
photos from any app's share sheet, with a line of their own, and sends it to Hench as one message in the main
conversation: their line, then the text, then the link. Photos are made upright and at most 1568 pixels on their
longest edge, a JPEG under 700 KB, so each `image.upload` fits a record once it's base64.

The app and the extension share the app group `group.com.gethench.app`. The app writes there which Mac to send
to (`share.mac`, `share.device`: its own device id, `share.name`) and whether that Mac takes iPhones through iCloud
(`share.cloud`: its `Mac` record says `allowsPhones`), whenever it connects and when it comes to the front; it clears
them when it forgets the Mac, and in the demo. With `share.cloud`, the extension saves the `Command` records itself,
in one atomic save: each photo's `image.upload`, then the `message.send` naming them, `at` 10 ms apart so the Mac
takes them in order. Their `Reply` records come back with this phone's device id, so the app deletes them as it does
its own. Otherwise, or when iCloud refuses, the share waits in the app group (`Shared/<uuid>/item.json` and its
photos) and the app sends it, through its outbox, the next time it is in front and connected. Not set up: the sheet
says to set Hench up first.

## Live Activity

Work on the computer shows as a Live Activity on the Lock Screen and in the Dynamic Island (`LiveWork` in the
`hench-cloud` module; the views in `Mobile/plugins/hench-live`, in the `HenchAlarms` widget extension): what they
asked, the app and step Hench is on, how long it's been, and an approval it waits for. It reads the main thread's
events: the app passes each pushed event (`liveEvents`), and the native sync passes `Event` records as they're fetched,
in the background too, so it keeps up while the app is suspended as far as iCloud's pushes wake it. One starts only
from a pushed event with the app in front (iOS allows no other way without a server), at the first `running` step on
the computer (a step with an app, not a quiet or web one) in the last two minutes; a thread read again only updates
or ends one, so old work never shows. The task's `done`, `failed` or `stopped` ends it with Hench's last words (or the summary, or the error), shown two
minutes more on the Lock Screen. With no news for 15 minutes it says to open Hench. There is only ever one, as the
computer works on one task at a time: starting one ends any other at once, and whenever the phone hears the Mac's
status (connecting, coming to the front, a status push), it ends any for a task that isn't running (one started in
the last 30 seconds is left, as the status may not know of it yet): a task whose end it missed while away. Forgetting
the Mac or leaving the demo ends every one.

An approval shows its title and detail. When the Mac takes iPhones through iCloud (`share.cloud`, under "Sharing to
Hench") and it isn't a purchase or a deletion, Allow and Don't Allow answer it from there: `AnswerHenchIntent`, a
`LiveActivityIntent` that iOS runs in the app after they unlock, saves the `approval.respond` command itself and shows
the answer at once. Otherwise, and for purchases and deletions (Face ID), the button opens Hench (`hench://work`),
where the approval waits over the conversation. The attributes type is in the app twice (the module and the app
target, for the intent) and in the extension; the copies must stay the same.

## Erasing

**Erase everything** on the Mac (Settings › Your Data) deletes Hench's zone, and with it every record above. The
Mac does this first and erases nothing on its own disk if it fails, so the two copies never disagree. An iPhone sees the
zone deleted in its next fetch, resets its local CloudKit state (keeping only commands it hasn't sent yet) and
reconnects; the Mac recreates the zone, empty, when it starts again.

## What CloudKit can't do here

- **The live picture.** Screenshots every 3 seconds instead; live only on the same network.
- **Streaming words.** A message appears whole (or in a few pieces), like a text.
- **Reaching a Mac that is asleep.** Commands wait in iCloud; the Mac handles them when it wakes, in order.

## Setting up

Once, in the Apple developer account of team `DSQ9H5MXFZ` (developer.apple.com › Certificates, Identifiers &
Profiles), and on the Mac that builds Hench.

1. **The container.** Identifiers › + › iCloud Containers: `iCloud.com.getaero.app`.
2. **The App IDs.** Identifiers › App IDs: `com.getaero.app` (macOS; register it if it isn't there), and turn on
   **iCloud** (CloudKit; Configure: check `iCloud.com.getaero.app`) and **Push Notifications**. The iPhone app's
   `com.gethench.app` gets the same two, with the same container, and the app group `group.com.gethench.app`; its
   extensions are `com.gethench.app.notifications` (iCloud, same container), `com.gethench.app.share` (iCloud and the
   app group) and `com.gethench.app.alarms` (none). Xcode's automatic signing registers the iPhone ones.
   `com.getaero.app` also needs **WeatherKit**, on both
   its Capabilities and its App Services tabs, for the `weather` tool (hench-device.md): `Resources/Hench.cloud.entitlements`
   claims it, so a profile made before WeatherKit was turned on stops the build ("doesn't grant
   com.apple.developer.weatherkit") until you download a new one (step 3). WeatherKit can take up to half an hour
   to start answering for a new App ID.
3. **The Mac's profile.** Profiles › + › Distribution › **Developer ID**, App ID `com.getaero.app`, the Developer ID
   Application certificate that `.aero-signing-identity` pins (`security find-identity -v -p codesigning` shows its
   hash), then Download. Keep the `.provisionprofile` outside the repository, and put its path in an untracked file at
   the repository's root:

   ```sh
   echo "$HOME/Library/Developer/Hench/Hench_Developer_ID.provisionprofile" > .aero-provisioning-profile
   ```

   `Scripts/build.sh` then embeds it (`Contents/embedded.provisionprofile`) and signs with
   `Resources/Hench.cloud.entitlements`, after checking that it is for `DSQ9H5MXFZ.com.getaero.app`, has not expired,
   includes the pinned certificate and grants every entitlement in that file; it stops if not, because macOS won't
   launch an app its profile doesn't cover. Without `.aero-provisioning-profile`, Hench is signed as before and Hench
   Cloud stays off. A profile lasts a year or so: download a new one when the build says it expired.
4. **The schema.** Save a CloudKit management token (made in the CloudKit Console, icloud.developer.apple.com, in
   your account's Settings; `save-token` opens it and asks for the token), then import:

   ```sh
   xcrun cktool save-token --type management
   xcrun cktool import-schema --team-id DSQ9H5MXFZ --container-id iCloud.com.getaero.app \
     --environment development --validate --file Sources/HenchLink/Cloud/schema.ckdb
   ```

   Or, without a token, in the CloudKit Console: container `iCloud.com.getaero.app` › Development › **Import
   Schema…** with the same file. Then in the Console, container `iCloud.com.getaero.app` › **Deploy Schema Changes…** to Production
   (cktool imports only to Development). Do the same after any change to the schema; Production only ever adds.
5. **Build and install** with `bash Scripts/build.sh --install`; it says "Embedding the Developer ID provisioning
   profile". The Mac must be signed in to iCloud with the same Apple ID as the iPhone. Hench's log
   (`~/Library/Logs/Hench/hench.log`) says "Hench Cloud is on", or why it is off; the setting is in Hench's Settings ›
   iPhone.

On the Mac, Hench Cloud runs only in the app's own process, never in `Hench mcp` or the other commands, and only when
the running app has the iCloud entitlement for the container: CloudKit ends a process that uses it without one.
