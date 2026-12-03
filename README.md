# Aero

Aero is a personal assistant you text, like a person: one ongoing conversation, from the Aero app on your iPhone
(`Mobile/`). It has access to your computers. The Mac runs Aero and is its server: each message is answered by Claude
(your own Claude Code, on your Claude plan), which acts on the Mac through **Aero SDK** ([docs](docs/aero-sdk.md)), the
layer that works in apps in the background. Other apps and planners can use Aero SDK too:
`Aero.app/Contents/MacOS/Aero mcp` serves it to any MCP client.

- **Text Aero from your iPhone**, on the same network ([Aero Link](docs/aero-link.md)) or from anywhere through your
  iCloud ([Aero Cloud](docs/aero-cloud.md)). Aero can also text you first: new mail that needs you, reminders you asked
  for ([docs](docs/aero-proactive.md)).
- **Anything risky asks first.** Before Aero sends, buys, deletes or closes something, it asks you to allow it, on your
  iPhone or on the Mac.
- **The Mac's window shows what Aero did there**: what you asked, each step, how it went, and the latest picture of the
  window it worked in, live while it works. You can stop it, or allow or refuse what it asks, from the Mac too. Texting
  Aero happens on the iPhone.
- **It works while your computer is locked.** Email, calendars, reminders, contacts, files and Aero's own browser need
  no screen, so Aero uses them first. Work that can only be done in an app's window waits: Aero texts you once that
  it'll do it when your computer is unlocked, then does it and texts you the result. Stop cancels it.
- **Aero's own browser** runs inside the app, off screen, with its own sign-ins. Aero uses it for sites (looking
  something up, filling in a form, booking), even while your computer is locked. Sign in to a site once in it
  (Window › Aero's Browser, or Settings), and Aero can use that site from then on.
- **It stays awake for you.** While plugged in, the Mac doesn't go to sleep when idle, so Aero can answer (Settings ›
  Power › Stay awake while plugged in, on by default). On battery it stays awake only while Aero works. Closing the
  lid or choosing Sleep still sleeps it.

## Download

[Download the latest release](https://github.com/shhivv/third-hand/releases/latest) for Apple Silicon Macs running macOS 14 or newer. Unzip the archive, move **Aero.app** to Applications, and open it. Release builds are Developer ID-signed and notarized by Apple. Aero thinks with [Claude Code](https://claude.com/claude-code), installed and signed in on the Mac.

## Build from source

You’ll need **Xcode 15 or newer**, an Apple Development or Developer ID signing certificate, and [Claude Code](https://claude.com/claude-code) signed in on the Mac.

```sh
git clone git@github.com:shhivv/third-hand.git
cd third-hand
./rebuild.sh
open "Aero.app"
```

In **Settings** (the gear at the bottom of the sidebar, or ⌘,):

1. Enable **Accessibility** so Aero can use your apps.
2. Enable **Screen Recording** so Aero can see the windows it works in.
3. Allow your **browsers** and **Mail**, so Aero can use them while you're away.
4. Check that **Claude** is ready: Claude Code installed, and signed in (`claude`, then `/login`).

Then open Aero on your iPhone and text it. An iPhone on the same Apple ID finds Aero through iCloud and connects by
itself; for one on another Apple ID, or without iCloud, scan the code in **Aero › Pair iPhone…**.

**Erase everything** (Settings › Your Data) deletes what Aero keeps: the conversation and its history, what it
remembers about you and the files it saved, paired iPhones, Claude Code's transcripts of Aero's sessions, and Aero's
settings, on the Mac and in your iCloud. Aero's copy in iCloud goes first; if iCloud can't be reached, nothing is
erased. Aero then reopens as new, and an iPhone on your Apple ID drops its copy when it sees the iCloud one gone.

To think with the Claude API and your own Anthropic API key instead of Claude Code, save the key with
`Aero.app/Contents/MacOS/Aero claude-key set` (the key on standard input; kept in the Keychain) and restart Aero.

The app runs on macOS 14+. Apple Intelligence is not required.

## How it works

- **Claude** answers each message, in one conversation that continues from message to message. What you text, and what
  Aero sees on the Mac while it helps, is sent to Anthropic through your Claude Code.
- **Aero SDK** does each step through the most direct way the Mac offers: an app's own data and scripting first, then
  its accessibility controls, then input sent to its window in the background, without taking over your screen. It
  checks the result and records what it changed.
- **Apple Vision** reads screen text on the Mac when an app's controls can't be read.
- Aero is **not offline**.

## Development

```sh
./rebuild.sh       # Build, sign, and update Aero.app
swift test         # Run tests without calling the live API
```

Always run the repository-root `Aero.app`. The build script keeps the same signing identity to preserve macOS permissions and retains the previous app in `.build/install.*`. Keep `.aero-signing-identity` on your machine; it is excluded from Git. If no certificate is available, create an Apple Development certificate in Xcode before building.

Settings shows current permission status. If macOS asks you to quit and reopen after granting access, reopen this same copy.

Diagnostic logs are written to `~/Library/Logs/Aero/aero.log`. Review logs before sharing.

Aero acts with your user's permissions: it opens apps, types, and can run commands. Stay nearby while it works on something that matters.

## Status

An early, experimental project. Some apps expose incomplete controls; icon-only interfaces, custom editors, and complex gestures may not work. Aero can stop without finishing, and what it reports still needs your judgment.

Issues and pull requests are welcome. Please include your macOS version, the app involved, and the steps to reproduce. Don’t include API keys or private screen content.

## License

[MIT](LICENSE) — Shiv Shanmugam · [shiv@tryisle.com](mailto:shiv@tryisle.com)
