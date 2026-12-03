const DAY = 24 * 60 * 60 * 1000;

function startOfDay(time: number) {
  const date = new Date(time);
  date.setHours(0, 0, 0, 0);
  return date.getTime();
}

function clock(time: number) {
  return new Date(time).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' });
}

/** Like Messages' list: "9:41 AM" today, "Yesterday", the weekday this week, else a short date. */
export function shortTime(time: number, now = Date.now()): string {
  const today = startOfDay(now);
  if (time >= today) return clock(time);
  if (time >= today - DAY) return 'Yesterday';
  if (time >= today - 6 * DAY) return new Date(time).toLocaleDateString(undefined, { weekday: 'long' });
  return new Date(time).toLocaleDateString(undefined, { month: 'numeric', day: 'numeric', year: '2-digit' });
}

/** Like the times between messages in Messages: the day ("Today") and the time ("9:41 AM"). */
export function dayAndTime(time: number, now = Date.now()): { day: string; time: string } {
  const today = startOfDay(now);
  const at = clock(time);
  if (time >= today) return { day: 'Today', time: at };
  if (time >= today - DAY) return { day: 'Yesterday', time: at };
  if (time >= today - 6 * DAY) {
    return { day: new Date(time).toLocaleDateString(undefined, { weekday: 'long' }), time: at };
  }
  const sameYear = new Date(time).getFullYear() === new Date(now).getFullYear();
  return {
    day: new Date(time).toLocaleDateString(undefined, {
      weekday: 'short',
      month: 'short',
      day: 'numeric',
      ...(sameYear ? {} : { year: 'numeric' }),
    }),
    time: `at ${at}`,
  };
}

/** A day heading for lists of work: "Today", "Yesterday", "Monday", "Nov 28". */
export function dayHeading(time: number, now = Date.now()): string {
  const today = startOfDay(now);
  if (time >= today) return 'Today';
  if (time >= today - DAY) return 'Yesterday';
  if (time >= today - 6 * DAY) return new Date(time).toLocaleDateString(undefined, { weekday: 'long' });
  const sameYear = new Date(time).getFullYear() === new Date(now).getFullYear();
  return new Date(time).toLocaleDateString(undefined, {
    month: 'short',
    day: 'numeric',
    ...(sameYear ? {} : { year: 'numeric' }),
  });
}
