# Texting first and following through

Hench texts the person first when something is worth it, as a capable friend would: an email that needs them, a
reminder they asked for, something Hench said it would check back on, a morning brief. And it follows through: work
they asked for later, and things they asked it to watch for, get done on the Mac without them asking again. It
happens on the Mac (`Sources/HenchLink/Proactive/`); the phone only sees the result: ordinary messages from Hench, and
ordinary work in the main conversation.

## What it hears about

- **New mail.** `MailWatcher` watches the inboxes while Mail runs and Hench may control it (it never starts Mail):
  every two minutes it asks Mail for the inboxes' unread count, which Mail answers at once (80 ms), and looks for new
  messages (a search that takes Mail a few seconds) when that has changed, and every ten minutes in any case, for mail
  read elsewhere before Hench noticed it. Mail that is obviously bulk is skipped before the model sees it: no-reply senders, senders named like
  machines (`notifications@`, `newsletter@`, `news@`…), mailing services and the subdomains companies send bulk mail
  from (`email.`, `e.`, `news.`, Substack, Mailchimp…), "view in browser" or "unsubscribe" near the top, and junk. Mail
  about plans of theirs is never skipped (unless it's junk), whoever sends it: a flight, a booking, a reservation, an
  itinerary, tickets, an appointment, judged from words near its top ("your flight", "booking reference", "boarding
  pass"…). What is left gets 5 seconds for what came in with it, then is looked at in one turn (the newest 15 are
  shown, each with the id `email_read` takes and, when the Gmail connector is there, `rfc822msgid:` for Gmail's
  search). For mail about a plan, Hench reads it, says what it is in a line and offers what they'd want next, as a
  question: adding it to their calendar if it isn't there yet, and the obvious next thing (somewhere to stay, a way to
  the airport). It does none of it until they answer, in the conversation.
- **Follow-ups.** The planner schedules them with the Hench SDK operation `follow_up`: `schedule` (`at`: an ISO 8601
  time, local unless it has an offset, or a time from now such as "in 2 hours"; `about`: what it's for; `kind`:
  `reminder` when they asked to be reminded, the default, `check` when it's Hench's own idea to check back, `task` or
  `watch`, below), `list`, and `cancel` (`id`). They are kept in `~/Library/Application Support/Hench/follow-ups.json`.
  Only the Hench app offers the operation, since the app sends them. A step reads "Reminder set for Friday 9:00" and
  is not work on the Mac.
- **Work for later** (`kind: task`, "send Kim the report at 9 tomorrow"). At its time Hench posts "Doing what you
  asked: …" and does `about` in the main thread, as if they had just asked (`LinkCoordinator.startOwnWork`): its steps
  show on the phone, and anything risky waits for their approval there. It waits while Hench is busy with them.
- **Watches** (`kind: watch`, "tell me when it's under $300", "if Sam hasn't replied by Friday, nudge him"). `every`
  (at least 30 minutes, at most a week) and `until` (default two weeks, at most 90 days); `at`, the first check,
  defaults to `every` from now. Each check is a turn of Hench's own: it looks (mail, memory, web search, or
  `web_open`/`web_read` in Hench's browser), and either answers `[quiet]`, or tells them it happened and ends the watch
  with `follow_up cancel`. Otherwise the watch is checked again `every` later, and last at `until`, a check that
  always tells them how it stands. With `then` (what they asked Hench to do when it's time), the check answers `[do]`
  and a line for them: the watch ends, the line is posted, and `then` runs as work, as above.
- **The morning brief.** Once a day at their time (8:00 unless they change it), a turn of Hench's own looks at
  today's calendar, mail from the last day that needs them, texts waiting on their reply, reminders due, and what it's
  watching or following up on,
  and texts them a few lines, or `[quiet]` when there's nothing. It may save email drafts for replies that are plainly
  needed, and offer to send them. Settings › iPhone › Morning brief (UserDefaults `MorningBrief`, `MorningBriefAt` in
  minutes after midnight), or the `morning_brief` operation when they ask in a text (`status`, `on`, `off`, `set`
  with `at`: "7:30", "7am"). Not sent within four hours of its time (the Mac asleep, Hench busy all morning), it is
  skipped for the day.

## A turn of its own

Each time, Hench runs one turn of the planner in a hidden thread (`proactive`), with a planner session of its own, so
it remembers what it already told them. The turn's message starts as every turn's does (the time, and the memory when
it has changed), then the conversation in the main thread since the last such turn, then what happened: the new
mail, or the follow-ups due. It ends: if this isn't worth interrupting them for, answer exactly `[quiet]`; otherwise
write the text to send them, short, in Hench's voice.

- The turn only reads: `calendar_events`, `contacts_search`, `email_read`, `email_search`, `email_status`, the file
  tools that read (memory), `follow_up`, `messages_read`, `notes_read`, `reminders_list`, web search, and `web_open`/`web_read` in
  Hench's own browser.
  It may also save an email draft (`email_draft`), which sends nothing and opens no window. Anything that would send,
  buy, delete or close is not there, and an approval one still raised is denied, never shown. If something needs
  doing, the text asks them, and the main conversation does it when they answer, unless they already asked for it
  (a watch's `then`, which the turn starts with `[do]`).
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
| Free | A turn of its own starts only when no turn of the person's runs and no message of theirs waits. For mail, Hench's own checks, watches and the brief, Hench must also have been free for 15 seconds. |
| The person first | Their message stops a turn of Hench's own at once, and theirs starts as soon as it has stopped; the same mail or follow-up is tried again later. |
| Quiet hours | 22:30 to 07:30, local time. New mail, Hench's own checks and watches wait until 07:30; a reminder or work they set for a time goes out at that time, and the brief at the time they chose. |
| Mail | At most one turn about mail every 30 seconds, and six texts about mail a day (`[quiet]` doesn't count). Past the cap, the day's mail is left for them. |
| "Text me first" | Hench's Settings › iPhone (UserDefaults `TextsFirst`, on by default). Off: the inboxes aren't watched, mail waiting is dropped, Hench's own checks are dropped when due, and there's no brief; reminders, work and watches they asked for still go on. |

Hench looks every 15 seconds. What it keeps between runs (mail waiting, the last turn about mail, today's count) is in
`~/Library/Application Support/Hench/proactive.json`; the hidden thread is kept with the others, in
`Link/threads/proactive.json`.

## Tests

`Tests/HenchLinkTests/ProactiveTests.swift` runs the real coordinator with a scripted planner, a fake mail source and a
clock moved by hand: batching and caps, quiet hours, `[quiet]`, a text posted once and heard once, the person's
message first, approvals denied, follow-ups scheduled, listed, cancelled and sent, watches checked until their last
check, a watch's `[do]` starting its work, work for later waiting while Hench is busy, the brief once a day and
skipped when missed, `morning_brief`, and the setting off.
