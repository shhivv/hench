const DAY = 24 * 60 * 60 * 1000;

function startOfDay(time: number) {
  const date = new Date(time);
  date.setHours(0, 0, 0, 0);
  return date.getTime();
}

/** Like Messages: "9:41 AM" today, "Yesterday", the weekday this week, else a short date. */
export function shortTime(time: number, now = Date.now()): string {
  const today = startOfDay(now);
  if (time >= today) return new Date(time).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' });
  if (time >= today - DAY) return 'Yesterday';
  if (time >= today - 6 * DAY) return new Date(time).toLocaleDateString(undefined, { weekday: 'long' });
  return new Date(time).toLocaleDateString(undefined, { month: 'numeric', day: 'numeric', year: '2-digit' });
}
