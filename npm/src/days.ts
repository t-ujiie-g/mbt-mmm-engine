// Days as the engine counts them: whole days since 1970-01-01 (UTC), a Thursday.

const MS_PER_DAY = 86_400_000;
const DAYS_PER_WEEK = 7;
/** The weekday of 1970-01-01, Monday being 0. */
const EPOCH_WEEKDAY = 3;
/** The last day of the week, Sunday, Monday being 0. */
export const LAST_WEEKDAY = 6;

/** The date of `day` as `YYYY-MM-DD`. */
export const isoDay = (day: number): string => new Date(day * MS_PER_DAY).toISOString().slice(0, 10);

/** The month of `day` as `YYYY-MM`. */
export const isoMonth = (day: number): string => isoDay(day).slice(0, 7);

/** The day of the week of `day`, Monday 0 to Sunday 6. */
export const weekdayOf = (day: number): number => (((day + EPOCH_WEEKDAY) % DAYS_PER_WEEK) + DAYS_PER_WEEK) % DAYS_PER_WEEK;

/** Whether `text` is `YYYY-MM-DD` and names a day of the calendar. */
export function isIsoDay(text: string): boolean {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(text);
  if (match === null) return false;
  const [year, month, day] = match.slice(1).map(Number);
  const ms = Date.UTC(year, month - 1, day);
  return Number.isFinite(ms) && isoDay(ms / MS_PER_DAY) === text;
}
