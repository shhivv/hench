# Hench on the iPhone: what Hench can do there

Hench can use the person's iPhone the way it uses their Mac: as something it has access to. iOS doesn't let an app
control other apps, so this is what Apple's frameworks let the Hench iPhone app do itself, with the person's
permission, plus what the Mac can do for the iPhone through iCloud.

| Tool (planner) | Runs on | Through | Notes |
|---|---|---|---|
| `reminders_create`, `reminders_list`, `calendar_events`, `calendar_create_event` | Mac (exists) | EventKit | Sync to the iPhone through iCloud and ring there. |
| `maps_search` | Mac | MapKit (`MKLocalSearch`) | Places by name or kind, near a place or coordinates. |
| `maps_directions` | Mac | MapKit (`MKDirections`) | Travel time and distance, by car, walking, transit (an estimate, where Maps has it) or cycling, leaving now or at a time. |
| `weather` | Mac | WeatherKit | Now, hourly and daily, for a place or coordinates, with Apple's attribution. Off (`unsupported`, suggesting the web) when the app lacks the entitlement. |
| `iphone_timer` | iPhone | AlarmKit (iOS 26) | `{action: set\|list\|cancel, seconds?, label?, id?}`. |
| `iphone_alarm` | iPhone | AlarmKit | `{action: set\|list\|cancel, at? (ISO local time), repeats? [weekday 1–7], label?, id?}`. |
| `iphone_location` | iPhone | Core Location | `{}` → `{latitude, longitude, accuracy_m, at, place?}` (place: reverse-geocoded name). |
| `iphone_open` | iPhone | `UIApplication.open` | `{url}`: Maps directions (`maps://?daddr=…`), a website, a Shortcut (`shortcuts://run-shortcut?name=…`). Only while the app is in front. |

Places are given by name (Maps geocodes them) or as coordinates: the person's own, from `iphone_location`, for
"near me" or "how long to get home". Results are compact (name, address, coordinates, distance, travel time) in the
units of the Mac's region, with a `maps_url` (`https://maps.apple.com/?…`: a pin, or `saddr`/`daddr`/`dirflg`
directions) that `iphone_open` opens in Maps.

What the Mac sends the phone, exactly:

- `iphone_timer`: `seconds` is a whole number, 1 to 86400; `label` at most 100 characters; only the fields its
  `action` uses are sent.
- `iphone_alarm`: `at` is always the local wall-clock time as `yyyy-MM-ddTHH:mm:ss`, no offset (the Mac turns
  "07:00" into the next 07:00, and a time with an offset into the Mac's local time); with `repeats`, only its time of
  day counts. `repeats` are weekdays as `Calendar` counts them, **1 Sunday to 7 Saturday**, sorted, each once.
- `iphone_location`: `{}`.
- `iphone_open`: `{url}`, any scheme but `file:`, `javascript:` and `data:`. A Shortcut (`shortcuts:` or
  `workflow:`) may do anything, so the Mac asks the person first, as an approval ("Run a shortcut on your iPhone?",
  "Runs the shortcut “Morning” on your iPhone"), and sends it only once approved.

What the phone answers (`data`; absent fields are left out):

- `iphone_timer` set: `{id, label?, seconds, ends_at, state}`; list: `{timers: [those]}`; cancel: `{cancelled: id}`.
- `iphone_alarm` set: `{id, label?, time ("HH:mm"), repeats?, fires_at, state}`; list: `{alarms: [those]}`;
  cancel: `{cancelled: id}`. `state` is `scheduled`, `countdown` (a timer, or a snoozed alarm), `paused` or
  `alerting`. A cancel or a list never asks for permission (nothing to list then); an unknown id is `invalid`.
- `iphone_location`: `{latitude, longitude, accuracy_m, at, place?}`. A fix is waited for 10 seconds at most (then
  `timeout`); the place is looked up for 4 seconds at most, and left out if not found by then.
- `iphone_open`: `{opened: url}`, answered before the link opens (the app leaves the front then). `http(s):`,
  `maps:`, `shortcuts:` and `workflow:` links are checked first: `failed` when nothing on the phone opens one.

On the phone, a timer counts down on the Lock Screen and in the Dynamic Island (AlarmKit's Live Activity, from the
app's widget extension) and rings with Stop and Repeat; an alarm rings with Stop and Snooze (9 minutes).
`iphone_location` and `iphone_open` need the app in front (location is "while using the app"): otherwise they fail
with `unavailable`. An action id is done once, whichever way it came.

## The Mac asking the iPhone

The planner's iPhone tools are Hench SDK operations on the Mac that ask a phone to do the work and wait for its
answer (20 seconds).

**On the local network**, the Mac sends a push and the phone answers with a request:

```json
{"type": "action", "id": "<uuid>", "name": "iphone_timer", "args": {"action": "set", "seconds": 600, "label": "Pasta"}}
{"type": "action.result", "id": "<uuid>", "ok": true, "data": {"id": "…", "ends_at": 1764750000000}}
{"type": "action.result", "id": "<uuid>", "ok": false, "error": {"code": "permission_denied", "message": "…"}}
```

The Mac answers the phone's `action.result` like any request: `{}`, or `not_found` when it no longer waits for that
id (answered already, or timed out) or the id was asked of another phone.

**Through iCloud** (docs/hench-cloud.md), the Mac saves an `Action` record (`action.<mac>.<uuid>`; plain `mac`,
`device` (the phone's own id), `at`; encrypted `json` = the push above) and the phone answers with an
`action.result` `Command` (`command.<mac>.<action uuid>`, its `json` the `action.result`). The Mac deletes the
Action when answered or after 2 minutes; one that timed out stays until then, so a phone that finds it late skips an
Action whose `at` is more than 20 seconds old. The phone takes Actions whenever it runs, connected or not (iCloud
wakes it for them), only drops one from its own synced copy (never deletes it in iCloud), and renews its `Device`
record's `seenAt` every minute while connected through iCloud.

**Which phone:** the one the person texted from most recently that is reachable now (connected on the local
network, or seen through iCloud in the last 2 minutes: a command from it, or its `Device` record's `seenAt`). A phone
connected on the local network is asked there, on its newest connection. If none is reachable, the tool fails with
`unavailable` and a sentence the planner can act on ("Their iPhone isn't reachable right now; it may be locked with
Hench closed"). For a reminder that must ring, the planner uses `reminders_create` instead, which always works.

**Errors** (`code`): `permission_denied` (the person hasn't allowed it; the message says where to allow it),
`unsupported` (iOS too old, e.g. AlarmKit before iOS 26), `unavailable`, `invalid`, `timeout`, `failed`. The phone's
code and message reach the planner as they are (any other code reads `failed`); the Mac gives `unavailable` and
`timeout` itself.

## Permissions on the iPhone

Each capability asks the first time Hench uses it, with Apple's own prompt and a usage description in Hench's voice
(e.g. "Hench sets timers and alarms when you ask it to."). If the app isn't in front when a first use needs the
prompt, the tool fails with `permission_denied` and the phone shows a one-tap "Allow" for it next time it opens.
The Hench details screen lists what Hench can use on this iPhone (Timers & Alarms, Location) with each one's state.

## In the chat

Setting a timer, an alarm or a reminder, opening something, looking up places or directions, and reading the
location or weather are not shown as work: Hench's reply says what it did ("Timer set, 10 minutes"). Their steps'
`tool`s are `iphone_timer`, `iphone_alarm`, `iphone_location`, `iphone_open`, `reminders_create`, `maps_search`,
`maps_directions` and `weather`, and `tasks.list` leaves them out. A running timer may show as a Live Activity
(AlarmKit's countdown UI) on the Lock Screen.
