// Days as the engine counts them: whole days since 1970-01-01 (UTC), a Thursday.
import type { Granularity } from "./types.ts";

export const MS_PER_DAY = 86_400_000;
const DAYS_PER_WEEK = 7;
/** The weekday of 1970-01-01, Monday being 0. */
const EPOCH_WEEKDAY = 3;

/** The date of `day` as `YYYY-MM-DD`. */
export const isoDay = (day: number): string => new Date(day * MS_PER_DAY).toISOString().slice(0, 10);

/** The month of `day` as `YYYY-MM`. */
export const isoMonth = (day: number): string => isoDay(day).slice(0, 7);

/** The day of the week of `day`, Monday 0 to Sunday 6. */
export const weekdayOf = (day: number): number => (((day + EPOCH_WEEKDAY) % DAYS_PER_WEEK) + DAYS_PER_WEEK) % DAYS_PER_WEEK;

/** The first day of the period after the one that starts on `start`. */
export function startAfter(start: number, period: Granularity): number {
  if (period !== "month") return start + (period === "week" ? DAYS_PER_WEEK : 1);
  const date = new Date(start * MS_PER_DAY);
  return Date.UTC(date.getUTCFullYear(), date.getUTCMonth() + 1, 1) / MS_PER_DAY;
}
