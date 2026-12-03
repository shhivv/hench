# Aero on the iPhone: what Aero can do there

Aero can use the person's iPhone the way it uses their Mac: as something it has access to. iOS doesn't let an app
control other apps, so this is what Apple's frameworks let the Aero iPhone app do itself, with the person's
permission, plus what the Mac can do for the iPhone through iCloud.

| Tool (planner) | Runs on | Through | Notes |
|---|---|---|---|
| `reminders_create`, `reminders_list`, `calendar_events`, `calendar_create_event` | Mac (exists) | EventKit | Sync to the iPhone through iCloud and ring there. |
| `maps_search` | Mac | MapKit (`MKLocalSearch`) | Places by name or kind, near a place or coordinates. |
| `maps_directions` | Mac | MapKit (`MKDirections`) | Travel time and distance, by car, walking or transit, leaving now or at a time. |
| `weather` | Mac | WeatherKit | Now, hourly and daily, for a place or coordinates. Off (says so) when the app lacks the entitlement. |
| `iphone_timer` | iPhone | AlarmKit (iOS 26) | `{action: set\|list\|cancel, seconds?, label?, id?}`. |
| `iphone_alarm` | iPhone | AlarmKit | `{action: set\|list\|cancel, at? (ISO local time), repeats? [weekday 1–7], label?, id?}`. |
| `iphone_location` | iPhone | Core Location | `{}` → `{latitude, longitude, accuracy_m, at, place?}` (place: reverse-geocoded name). |
| `iphone_open` | iPhone | `UIApplication.open` | `{url}`: Maps directions (`maps://?daddr=…`), a website, a Shortcut (`shortcuts://run-shortcut?name=…`). Only while the app is in front. |

## The Mac asking the iPhone

The planner's iPhone tools are Aero SDK operations on the Mac that ask a phone to do the work and wait for its
answer (20 seconds).

**On the local network**, the Mac sends a push and the phone answers with a request:

```json
{"type": "action", "id": "<uuid>", "name": "iphone_timer", "args": {"action": "set", "seconds": 600, "label": "Pasta"}}
{"type": "action.result", "id": "<uuid>", "ok": true, "data": {"id": "…", "ends_at": 1764750000000}}
{"type": "action.result", "id": "<uuid>", "ok": false, "error": {"code": "permission_denied", "message": "…"}}
```

**Through iCloud** (docs/aero-cloud.md), the Mac saves an `Action` record (`action.<mac>.<uuid>`; plain `mac`,
`device`, `at`; encrypted `json` = the push above) and the phone answers with an `action.result` `Command`. The
Mac deletes the Action when answered or after 2 minutes.

**Which phone:** the one the person texted from most recently that is reachable now (connected on the local
network, or seen through iCloud in the last 2 minutes). If none is, the tool fails with `unavailable` and a
sentence the planner can act on ("Their iPhone isn't reachable right now; it may be locked with Aero closed").
For a reminder that must ring, the planner uses `reminders_create` instead, which always works.

**Errors** (`code`): `permission_denied` (the person hasn't allowed it; the message says where to allow it),
`unsupported` (iOS too old, e.g. AlarmKit before iOS 26), `unavailable`, `invalid`, `timeout`, `failed`.

## Permissions on the iPhone

Each capability asks the first time Aero uses it, with Apple's own prompt and a usage description in Aero's voice
(e.g. "Aero sets timers and alarms when you ask it to."). If the app isn't in front when a first use needs the
prompt, the tool fails with `permission_denied` and the phone shows a one-tap "Allow" for it next time it opens.
The Aero details screen lists what Aero can use on this iPhone (Timers & Alarms, Location) with each one's state.

## In the chat

Setting a timer, an alarm or a reminder, opening something, and reading the location or weather are not shown as
work: Aero's reply says what it did ("Timer set, 10 minutes"). A running timer may show as a Live Activity
(AlarmKit's countdown UI) on the Lock Screen.
