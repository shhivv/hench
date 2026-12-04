# Texting first

Hench texts the person first when something is worth it, as a capable friend would: an email that needs them, a
reminder they asked for, something Hench said it would check back on. It happens on the Mac
(`Sources/HenchLink/Proactive/`); the phone only sees the result, an ordinary message from Hench.

## What it hears about

- **New mail.** `MailWatcher` looks at the inboxes every minute while Mail runs and Hench may control it (it never
  starts Mail). Mail that is obviously bulk is skipped before the model sees it: no-reply senders, senders named like
  machines (`notifications@`, `newsletter@`, `news@`…), mailing services and the subdomains companies send bulk mail
  from (`email.`, `e.`, `news.`, Substack, Mailchimp…), "view in browser" or "unsubscribe" near the top, and junk. What
  is left is gathered for two minutes from the first message, then looked at in one turn (the newest 15 are shown).
- **Follow-ups.** The planner schedules them with the Hench SDK operation `follow_up`: `schedule` (`at`: an ISO 8601
  time, local unless it has an offset, or a time from now such as "in 2 hours"; `about`: what it's for; `kind`:
  `reminder` when they asked to be reminded, the default, or `check` when it's Hench's own idea to check back), `list`,
  and `cancel` (`id`). They are kept in `~/Library/Application Support/Hench/follow-ups.json`. Only the Hench app offers
  the operation, since the app sends them. A step reads "Reminder set for Friday 9:00" and is not work on the Mac.

## A turn of its own

Each time, Hench runs one turn of the planner in a hidden thread (`proactive`), with a planner session of its own, so
it remembers what it already told them. The turn's message starts as every turn's does (the time, and the memory when
it has changed), then the conversation in the main thread since the last such turn, then what happened: the new
mail, or the follow-ups due. It ends: if this isn't worth interrupting them for, answer exactly `[quiet]`; otherwise
write the text to send them, short, in Hench's voice.

- The turn only reads: `calendar_events`, `contacts_search`, `email_read`, `email_search`, `email_status`, the file
  tools that read (memory), `follow_up`, `reminders_list`, and web search. Anything that would send, buy, delete or
  close is not there, and an approval one still raised is denied, never shown. If something needs doing, the text
  asks them, and the main conversation does it when they answer.
- The hidden thread is never listed (`threads.list`, `tasks.list`), can't be read, branched or deleted (`not_found`),
  and its events are never sent to phones or mirrored to iCloud. While it runs, `status` shows Hench free.
- `[quiet]` (anywhere in the answer) sends nothing. Any other answer is posted to the main thread: an `assistant`
  event with no `task_id`, which the phone shows as a message from Hench and Hench Cloud sends as a notification. The
  main thread's planner hears of it with its next turn, once: `[You texted them on your own, at 9:02: …]`.
- A reminder they asked for always reaches them: if the turn answers `[quiet]`, fails, or takes more than five
  minutes, Hench sends "Reminder: " and what it was for.

## When

| Rule | |
|---|---|
| Free | A turn of its own starts only when no turn of the person's runs and no message of theirs waits. For mail and Hench's own checks, Hench must also have been free for a minute. |
| The person first | Their message stops a turn of Hench's own at once, and theirs starts as soon as it has stopped; the same mail or follow-up is tried again later. |
| Quiet hours | 22:30 to 07:30, local time. New mail and Hench's own checks wait until 07:30; a reminder they set for a time goes out at that time. |
| Mail | At most one turn about mail every ten minutes, and six texts about mail a day (`[quiet]` doesn't count). Past the cap, the day's mail is left for them. |
| "Text me first" | Hench's Settings › iPhone (UserDefaults `TextsFirst`, on by default). Off: the inboxes aren't watched, mail waiting is dropped, Hench's own checks are dropped when due, and only reminders they asked for go out. |

Hench looks every 15 seconds. What it keeps between runs (mail waiting, the last turn about mail, today's count) is in
`~/Library/Application Support/Hench/proactive.json`; the hidden thread is kept with the others, in
`Link/threads/proactive.json`.

## Tests

`Tests/HenchLinkTests/ProactiveTests.swift` runs the real coordinator with a scripted planner, a fake mail source and a
clock moved by hand: batching and caps, quiet hours, `[quiet]`, a text posted once and heard once, the person's
message first, approvals denied, follow-ups scheduled, listed, cancelled and sent, and the setting off.
