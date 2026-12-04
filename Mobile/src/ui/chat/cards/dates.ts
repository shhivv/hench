const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

/** The day and month in a date as people write it ("Sat 6 Dec", "December 6", "6/12"), for the calendar tile. */
export function dayAndMonth(date: string): { day: string; month: string } | null {
  const words = date.toLowerCase();
  const month = MONTHS.find((name) => new RegExp(`\\b${name}`).test(words));
  const day = /\b(\d{1,2})(?:st|nd|rd|th)?\b/.exec(words.replace(/\b\d{4}\b/, ''))?.[1];
  return month && day ? { day, month: month.toUpperCase() } : null;
}
