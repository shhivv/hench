# Hench for iPhone

One iMessage-style conversation with Hench, your personal concierge: you text it like a friend who knows you, it texts
back, remembers, and gets things done, using your computer when something needs doing (in your own apps, while you can
watch, asking before anything risky). The app is about Hench, not the Mac: the Mac is Hench's host (it keeps the
conversation and the memory) and a computer Hench can use. It speaks Hench Link (`../docs/hench-link.md`) to Hench.app on
the Mac: straight to it on the same network, and through the person's own iCloud away from it (Hench Cloud,
`../docs/hench-cloud.md`).

Expo (SDK 58), iOS only, built locally. `ios/` is generated (`npx expo prebuild -p ios`) and not checked in.

## What's where in the app

- **The conversation** is the app: one thread, like a conversation in Messages, with no tab bar. At the top, Hench's
  picture and name; under them, only when it matters, "Connecting…" or "Offline". Replies stream in as bubbles, and
  Hench types (three dots) while it thinks. Your newest message says "Delivered" once the Mac has it and "Read" once
  Hench has started on it, until Hench replies; one sent while Hench is busy says "Waiting for Hench" and waits under
  Hench's reply to what came before, until its turn. Times show between messages after a gap of 15 minutes. A reply
  that only needs words is only words. Work on the computer shows as one compact bubble ("Working in Mail", the
  current step, the time, Stop) that opens to the steps and a live picture, and folds to one line when it's done
  ("Done in Mail · 4 steps"). Searching the web and saving to memory are quiet lines under the reply; setting a
  timer, an alarm or a reminder, opening something, finding places, directions, the location or the weather show
  nothing at all (Hench's reply says what it did).
- **Replies**, as inline replies in Messages: touch and hold a message and choose Reply. The message then shows "1
  Reply" / "3 Replies" under it, which opens the replies (their own thread, starting with the message they reply to).
  A reply thread left without a reply in it is deleted, as a reply in Messages exists only once it's sent.
- **Hench's details** (tap Hench's name at the top), like a contact's: Access (the computer, with Connected, Working now
  or Offline, which opens the **computer**: what Hench is doing there now with its live picture, its permissions there,
  everything it has done by day, and the Mac's Hench version and address; then Timers & Alarms and Location on this
  iPhone, each with its state and Allow or Settings), Threads, Memory, Thinking, and Forget This iPhone.
- **On this iPhone** (`../docs/hench-device.md`), Hench sets timers and alarms (AlarmKit, iOS 26: a timer counts down
  on the Lock Screen and in the Dynamic Island), finds where you are, and opens links, Maps directions and Shortcuts,
  when the Mac's Hench asks: on the local network, or through iCloud even with the app closed. Each asks with Apple's
  prompt the first time, while the app is open; asked while it's closed, it fails, and the conversation offers a
  one-tap Allow next time you open it. Finding where you are and opening things work only while the app is open.
- Approvals come up as a sheet over any screen, Hench's details and the live picture included.

## Hench Cloud

Away from the Mac's network the app reaches it through CloudKit, in the person's private iCloud database (container
`iCloud.com.getaero.app`, Hench's zone, Production), with no server of ours. The Apple ID is the pairing: Set Up finds the
Macs with Hench on it and, with one, just connects (with more, you pick; with none yet, it looks again every 5 seconds
and connects once Hench opens on one); then it asks the Mac for a local-network
credential (`device.link`), so the phone goes straight to the Mac whenever they share a network. The QR code stays for
iCloud signed out or another Apple ID.

Through iCloud, reads (the conversation, threads, the computer's work) come at once from the copy synced to the phone,
offline too; the rest are `Command` records the Mac answers with a `Reply` within a second or two while it's awake;
the picture of the window Hench works in is a screenshot every few seconds. Notifications come from the Mac's `Alert`
records: the push says only "New message", and the notification service extension (`HenchNotifications`) fetches and
decrypts the real words on the phone. Permission is asked after your first exchange with Hench.

To try it you need, once: the App IDs `com.gethench.app` (iCloud with CloudKit in container
`iCloud.com.getaero.app`, Push Notifications, and the app group `group.com.gethench.app`),
`com.gethench.app.notifications` (the same iCloud), `com.gethench.app.share` (the same iCloud and app group) and
`com.gethench.app.alarms` (none), all registered in team DSQ9H5MXFZ (Xcode's automatic signing registers them), the schema deployed to Production (`../docs/hench-cloud.md`, Setting up), and the simulator or iPhone signed in
to iCloud with the Mac's Apple ID (in the Simulator: Settings › Sign in). An older build without the native module
simply has no iCloud.

## Develop against the mock Mac

```sh
npm install
npm run mock-mac              # prints a pairing link for 127.0.0.1 (add `-- --lan` for a phone on Wi-Fi)
npx expo run:ios --device "iPhone 17"
xcrun simctl openurl <simulator UDID> "<the hench://pair?… link the mock printed>"
```

The mock listens on 47800, or the next free port up to 47809 (Hench.app may already hold 47800). Pass the simulator's
UDID (from `xcrun simctl list devices`) rather than `booted` when more than one simulator is running.

It behaves like the Mac: one main thread that is always there, side threads branched from a message, one task at a
time across threads, and messages sent while it's busy waiting their turn (those waiting in one thread are answered
together). Most replies are only words: try "hey", "what can you do?" or "thanks". "Email Sam that I'm running late"
works in Mail, "order The Overstory" in Safari (one step fails and is retried), "clean up my Downloads" in Finder, each
with an approval; "what's the weather?" searches the web; "remember that Sam is vegetarian" saves to memory. "Set a
timer for 10 minutes", "wake me at 7:30", "where am I?" and "directions to the Ferry Building" ask the phone, as quiet
steps (`xcrun simctl location <UDID> set 37.7955,-122.3937` gives the simulator a place).

Type `help` in its terminal for commands: a new pairing code, `say <words>` (Hench texts first), `action <name> [json]`
(asks the phone, e.g. `action iphone_timer {"action":"set","seconds":60}`), the planner signed out, a permission
missing, dropped connections. `MOCK_PACE=3 npm run mock-mac` runs three times slower (handy for watching
or screenshots), `MOCK_READ_SECONDS` sets how long a message is only "Delivered" before Hench starts on it (0.6 by
default), and `APPROVAL_SECONDS=15` makes approvals expire sooner. Its state is in `tools/.mock-mac/`; delete
`state.json` there to start the conversation over (then pair again).

On a physical iPhone, run the mock with `-- --lan` so the link lists this Mac's `.local` name and LAN addresses, then
get the link to the phone (a note synced through iCloud works) and tap it. The first connection asks for Local Network
access.

## Checks

```sh
npx tsc --noEmit
npm test
npm run lint
```

## Release build

```sh
npx expo run:ios --device "iPhone 17" --configuration Release   # simulator
npx expo run:ios --device --configuration Release               # a connected iPhone (choose it when asked)
```

React Native and some Expo modules come prebuilt in a Debug and a Release flavor, swapped by a build phase. If a build
fails to link (`facebook::react::Sealable` undefined) or the app crashes at launch in `Props::Props`, the prebuilt
flavor on disk doesn't match the configuration: `cd ios && pod install`, or `npx expo prebuild -p ios --clean`.

## Layout

- `src/app/`: screens (expo-router). `index` is the conversation; `thread/[id]` the replies to a message; `hench/` Hench's
  details (a sheet) with `computer` pushed inside it; then Set Up (`connect`) and the full-screen live view.
  `hench://hench` and `hench://thread/<id>` open those screens (handy with `xcrun simctl openurl`).
- `src/link/`: the protocol (`protocol.ts`), pairing links, the transport (local network or iCloud), the
  client and the connection controller (sending, queueing, branching, the Mac's work, `device.link`). `cloud.ts` mirrors
  the synced copy, `cloudSocket.ts` is the connection through iCloud, `discovery.ts` what Set Up offers from it, and
  `notifications.ts` when to ask for notifications and where a tap goes.
- `src/device/`: what Hench does on this iPhone: running an `action` and answering it (`actions.ts`), taking `Action`
  records from iCloud (`cloudActions.ts`), and what Hench may use here, with the Allow offer (`access.ts`).
- `src/state/`: the store, applying events by id and `seq` and counting replies (`events.ts`), folding a thread into
  chat items with times and receipts (`fold.ts`), and the list of work on the computer (`tasks.ts`).
- `src/ui/`: shared views. `chat/` is the conversation (bubbles, the work bubble, the message menu); `work.tsx` the
  steps and live picture; the approval sheet and banners.
- `modules/hench-socket/`: a local Expo module: a `URLSessionWebSocketTask` pinned to the Mac's certificate fingerprint.
- `modules/hench-cloud/`: a local Expo module: a `CKSyncEngine` on the private database with its copy in SQLite, the
  records the phone writes, notification permission, the `Alert` subscription and taps.
- `modules/hench-device/`: a local Expo module: AlarmKit timers and alarms, one location fix with its place, opening
  links, and each one's permission.
- `plugins/withHenchCloud.js`: adds the notification service extension (`plugins/hench-notifications/`) to the generated
  project, with the app's iCloud entitlements; `plugins/withHenchAlarms.js` the widget extension with a timer's
  countdown (`plugins/hench-alarms/`). Both use `plugins/extensionTarget.js`. The app's own entitlements, usage
  descriptions and iOS 17 are in `app.json`.
- `tools/mock-mac.mjs`: a stand-in for the Mac side; `tools/frames/` holds the window pictures it sends.
