# Hench

A personal concierge you text from your iPhone. It runs on your Mac, thinks with Claude, and uses your apps for you.

- **Text it like a person.** One ongoing conversation, at home or away.
- **Risky things ask first.** Before it sends, buys or deletes anything, you allow it on your phone.
- **Works while your Mac is locked.** Mail, calendar, files and Hench's own browser don't need the screen. Anything
  that does waits until you unlock.
- **Sign in from your iPhone** with Apple Passwords. Claude never sees your password.
- **No Hench servers.** Your phone and Mac talk directly or through your own iCloud. Only Claude sees what you text.

## Get started

**Download** the notarized Mac app from [Releases](https://github.com/shhivv/hench/releases/latest) (Apple silicon,
macOS 14+): unzip it, move Hench to Applications and open it. It thinks with your own
[Claude Code](https://claude.com/claude-code) (`claude`, then `/login`) or your own Anthropic API key.

**Or build it yourself.** You need macOS 14+, Xcode 15+, an Apple signing certificate and
[Claude Code](https://claude.com/claude-code).

1. Build and open the Mac app:
   ```sh
   git clone git@github.com:shhivv/hench.git && cd hench
   ./rebuild.sh && open Hench.app
   ```
2. In Hench's Settings, turn on **Accessibility** and **Screen Recording**, and sign in to Claude Code (`claude`, then
   `/login`).
3. Install the iPhone app from [`Mobile/`](Mobile/README.md) and open it. On the same Apple ID it connects by itself.

## Learn more

- [The iPhone and the Mac](docs/hench-link.md) · [Through iCloud](docs/hench-cloud.md) ·
  [Texting you first](docs/hench-proactive.md) · [Hench SDK](docs/hench-sdk.md), which any MCP client can use
- **Erase everything:** Settings › Your Data.
- **Logs:** `~/Library/Logs/Hench/hench.log`

## Development

```sh
./rebuild.sh   # build, sign and install Hench.app
swift test
```

Always run the `Hench.app` at the repository root. The build keeps the same signing identity, so macOS permissions
survive updates.

## Status

Early and experimental. Hench acts with your permissions, so keep an eye on anything that matters. Issues and pull
requests are welcome.

## License

[MIT](LICENSE) — Shiv Shanmugam
