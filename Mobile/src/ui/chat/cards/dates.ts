const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

/**
 * An hour short enough for six forecast columns across a card: "9 PM" → "9PM", "9:30 PM" → "9:30" (the hours read in
 * order, so the period isn't needed), "21:00" as it is.
 */
export function shortHour(time: string): string {
  const parts = /^\s*(\d{1,2})(?::(\d{2}))?\s*([ap])\.?\s*m\.?\s*$/i.exec(time);
  if (!parts) return time.trim();
  const [, hour, minutes, period] = parts;
  return !minutes || minutes === '00' ? `${hour}${period.toUpperCase()}M` : `${hour}:${minutes}`;
}

/** The day and month in a date as people write it ("Sat 6 Dec", "December 6", "6/12"), for the calendar tile. */
export function dayAndMonth(date: string): { day: string; month: string } | null {
  const words = date.toLowerCase();
  const month = MONTHS.find((name) => new RegExp(`\\b${name}`).test(words));
  const day = /\b(\d{1,2})(?:st|nd|rd|th)?\b/.exec(words.replace(/\b\d{4}\b/, ''))?.[1];
  return month && day ? { day, month: month.toUpperCase() } : null;
}
