# Configuring Aero SDK

Aero SDK (the host) reads its settings in four layers. Each layer overrides the one before it:

1. **Compiled defaults.** These are the values in the table below.
2. **Preferences** in the domain `com.getaero.app` that are not forced. This covers `defaults write com.getaero.app …` and MDM "set once" values.
3. **The user's settings file**, `~/Library/Application Support/Aero/host-settings.json`. It is a JSON object that uses the same key names.
4. **Forced managed preferences** for `com.getaero.app`, from an MDM configuration profile. The host reads them with `CFPreferencesCopyAppValue` and checks them with `CFPreferencesAppValueIsForced`. A forced key is locked: the settings file cannot override it, and changing it from the app fails with `config_locked`.

If a value has the wrong type, the host ignores it, keeps the value from the layer below, and logs the problem. `status` reports every key with its effective value, the layer it came from, and whether it is locked.

## Keys

| Key | Type | Default | Meaning |
|---|---|---|---|
| `AllowedApps` | array of bundle ids | `[]` | When the list is not empty, the host observes and acts only on these apps. A trailing `*` matches a prefix, as in `com.microsoft.*`. |
| `DeniedApps` | array of bundle ids | `[]` | The host never observes or acts on these apps. This list wins over `AllowedApps`. |
| `PrivateAPIsEnabled` | bool | `true` | Allows private macOS APIs, such as SkyLight input to background apps and accessibility hierarchy reads. When it is off, the host uses public channels only, and features that need a private API fail with `private_api_unavailable`. |
| `RawInputToolsEnabled` | bool, or `{"local": bool, "remote": bool}` | local `true`, remote `false` | Controls the coordinate and keyboard tools (`click_at`, `drag`, `scroll_at`, `press`, `type_text`). A bool sets the value for both kinds of caller. |
| `ShellEnabled` | bool | `true` | Allows shell commands in the host's own process group. Shell commands are not confined to `FileWriteRoots`, so turn this off to make that limit binding. |
| `ScriptingEnabled` | bool | `true` | Allows AppleScript, JXA, Shortcuts and Safari JavaScript. |
| `FileWriteRoots` | array of paths | `~`, `/tmp` and the temporary directory | File writes must stay inside one of these directories. `~` expands, and symlinks are resolved. Some paths are always protected, whatever the roots: the host's own state, the Keychains folder, LaunchAgents, `~/.ssh` and this app's preferences. |
| `ApprovalRequiredRisks` | array of `delete`, `send`, `purchase`, `close` | `[]` | Actions in these risk categories always need out-of-band approval, even when the task allows the risk. A risk that the task does not allow, and that is not in this list, is refused with `risk_not_allowed`. |
| `AuditLogDirectory` | path | `~/Library/Application Support/Aero/audit` | Where the hash-chained audit log is written. |
| `AuditExportCommand` | string or array of strings | none | A command that receives each batch of new audit records as JSON lines on stdin. A string runs through `/bin/sh -c`. An array runs directly, with the first item as the executable. If the command fails, the batch is sent again with the next one. |
| `TracesEnabled` | bool | `false` | Records redacted step traces for training an on-device model. Traces stay on this Mac. |
| `TelemetryEnabled` | bool | `false` | Sends anonymous usage telemetry. |
| `KillSwitchOnUserInput` | bool | `false` | Stops running tasks when someone uses the local keyboard or mouse. The host's own input is marked and ignored. Off by default because on a person's own Mac the host works in the background while they keep working; turn it on for dedicated, unattended agent Macs. The hotkey stops tasks either way. |
| `KillSwitchHotkey` | chord string | `CTRL+ALT+MOD+PERIOD` (⌃⌥⌘.) | A global chord that stops every running task. It uses arc-cua chord syntax and needs at least one modifier. |
| `MaxConcurrentTasks` | integer, 1–16 | `2` | The number of tasks that can run at once. Further tasks wait in `QUEUED`. |

## Protected targets

These rules are built in, and no setting turns them off. The host refuses every action except observing, and some of these targets cannot be observed either:

- **Terminals:** Terminal, iTerm2, Ghostty, Warp, kitty, Alacritty, WezTerm and Hyper.
- **Aero itself.**
- **Security prompts:** SecurityAgent, loginwindow, UserNotificationCenter (which shows privacy and TCC prompts), coreautha, CoreServicesUIAgent and the LocalAuthentication UI.
- **Keychain Access and Passwords.** The host cannot observe these either, because what they show is secret.
- **System Settings.** Input to it is denied entirely, which covers the privacy panes.

## Example configuration profile payload

```xml
<dict>
    <key>PayloadType</key>
    <string>com.getaero.app</string>
    <key>DeniedApps</key>
    <array><string>com.example.trading</string></array>
    <key>RawInputToolsEnabled</key>
    <dict><key>local</key><true/><key>remote</key><false/></dict>
    <key>ShellEnabled</key>
    <false/>
    <key>ApprovalRequiredRisks</key>
    <array><string>send</string><string>purchase</string></array>
    <key>AuditExportCommand</key>
    <string>/usr/local/bin/forward-to-siem --source aero</string>
</dict>
```

Keys delivered in a configuration profile are forced, so users cannot change them.

The preference domain is `com.getaero.app`, the app's bundle ID. It was `com.aero.app` until another developer's
claim on that ID moved the app, and `com.thirdhand.app` before the app was renamed: Aero copies the user's own settings
from the newest of those that has any on first launch, but profiles that force settings have to name `com.getaero.app`.
Settings of what Aero no longer has (the relay's `AeroRelayURL`, the ChatGPT and Codex planners', the bundled arc-cua
driver's) are deleted from `com.getaero.app` at launch (`HostPaths.retiredPreferences`).
