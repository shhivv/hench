# Aero for iPhone

A conversation with Aero, your clone on your Mac: you text it like a person, it texts back, and when something needs
doing on the Mac it does it in your own apps while you watch, asking before anything risky. It speaks Aero Link
(`../docs/aero-link.md`) to Aero.app on the Mac.

Expo (SDK 58), iOS only, built locally. `ios/` is generated (`npx expo prebuild -p ios`) and not checked in.

## What's where in the app

- **Aero** (first tab): the main chat. Replies stream in as bubbles; Aero types (three dots) while it thinks. A reply
  that only needs words is only words. Work on the Mac shows as one compact bubble (the app, the current step, the
  time, Stop) that opens to the steps and a live picture, and folds to one line when it's done ("Done in Mail · 4
  steps"). Searching the web and saving to memory are quiet lines under the reply, not work on the Mac. You can send
  at any time: a message sent while Aero is busy shows as waiting, under Aero's reply to what came before, until its
  turn. Long-press a message to copy it or reply in a new thread. The button on the left lists side threads.
- **Mac** (second tab): what Aero is doing on the Mac now, with the live picture, then the history of work on the Mac.
  Tap one to see it in its chat.
- Approvals come up as a sheet over any screen. Settings is the gear button.

## Develop against the mock Mac

```sh
npm install
npm run mock-mac              # prints a pairing link for 127.0.0.1 (add `-- --lan` for a phone on Wi-Fi)
npx expo run:ios --device "iPhone 17"
xcrun simctl openurl <simulator UDID> "<the aero://pair?… link the mock printed>"
```

The mock listens on 47800, or the next free port up to 47809 (Aero.app may already hold 47800). Pass the simulator's
UDID (from `xcrun simctl list devices`) rather than `booted` when more than one simulator is running.

It behaves like the Mac: one main thread that is always there, side threads branched from a message, one task at a
time across threads, and messages sent while it's busy waiting their turn (those waiting in one thread are answered
together). Most replies are only words: try "hey", "what can you do?" or "thanks". "Email Sam that I'm running late"
works in Mail, "order The Overstory" in Safari (one step fails and is retried), "clean up my Downloads" in Finder, each
with an approval; "what's the weather?" searches the web; "remember that Sam is vegetarian" saves to memory.

Type `help` in its terminal for commands: a new pairing code, `say <words>` (Aero texts first), the planner signed out,
a permission missing, dropped connections. `MOCK_PACE=3 npm run mock-mac` runs three times slower (handy for watching
or screenshots), and `APPROVAL_SECONDS=15` makes approvals expire sooner. Its state is in `tools/.mock-mac/`; delete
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

- `src/app/`: screens (expo-router). `(tabs)/` holds the two tabs, `(chat)` and `mac`; then a side thread
  (`thread/[id]`), the list of side threads, Connect, Settings and the full-screen live view.
- `src/link/`: the protocol (`protocol.ts`), pairing links, the transport (local network or the relay), the client and
  the connection controller (sending, queueing, branching, the Mac's work).
- `src/state/`: the store, applying events by id and `seq`, folding a thread into chat items (`fold.ts`), and the
  list of work on the Mac (`tasks.ts`).
- `src/ui/`: shared views. `chat/` is the conversation (bubbles, the work bubble, the message menu); `work.tsx` the
  steps and live picture; the approval sheet and banners.
- `modules/aero-socket/`: a local Expo module: a `URLSessionWebSocketTask` pinned to the Mac's certificate fingerprint,
  and the end-to-end encrypted relay channel.
- `tools/mock-mac.mjs`: a stand-in for the Mac side; `tools/frames/` holds the window pictures it sends.
