# Aero for iPhone

Runs tasks on your Mac from the phone, shows each step and a live picture of the window being worked in, and asks
before anything risky. It speaks Aero Link (`../docs/aero-link.md`) to Aero.app on the Mac.

Expo (SDK 58), iOS only, built locally. `ios/` is generated (`npx expo prebuild -p ios`) and not checked in.

## Develop against the mock Mac

```sh
npm install
npm run mock-mac              # prints a pairing link for 127.0.0.1 (add `-- --lan` for a phone on Wi-Fi)
npx expo run:ios --device "iPhone 17 Pro"
xcrun simctl openurl booted "<the aero://pair?… link the mock printed>"
```

The mock listens on 47800, or the next free port up to 47809 (Aero.app may already hold 47800). Type `help` in its
terminal for commands: a new pairing code, the planner signed out, a permission missing, dropped connections.
Requests that mention buying or ordering play a purchase; deleting or clearing plays a Finder clean-up; anything else
writes an email. Each pauses for an approval. `MOCK_PACE=3 npm run mock-mac` runs three times slower, and
`APPROVAL_SECONDS=15` makes approvals expire sooner.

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
npx expo run:ios --configuration Release                    # simulator
npx expo run:ios --device --configuration Release           # a connected iPhone (choose it when asked)
```

## Layout

- `src/app/`: screens (expo-router): Connect, Home, Thread, Settings, the full-screen live view.
- `src/link/`: the protocol (`protocol.ts`), pairing links, the client and the connection controller.
- `src/state/`: the store, applying events by id and `seq`, and folding a thread into what the screen shows.
- `src/ui/`: shared views, including the approval sheet and the live activity card.
- `modules/aero-socket/`: a local Expo module: a `URLSessionWebSocketTask` pinned to the Mac's certificate fingerprint.
- `tools/mock-mac.mjs`: a stand-in for the Mac side; `tools/frames/` holds the window pictures it sends.
