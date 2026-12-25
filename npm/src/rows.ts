// Rows of JSON as the text the engine's reader of tables takes (FORMATS.md "Rows").
import { isoDay } from "./days.ts";

const MS_PER_MINUTE = 60_000;
const MS_PER_DAY = 86_400_000;
/** A day written with the time 0:00, as `JSON.stringify` writes a `Date` at midnight. */
const MIDNIGHT = /^(\d{4}-\d{2}-\d{2})T00:00(?::00(?:\.0+)?)?(?:Z|[+-]\d{2}:?\d{2})?$/;

/** The day of `date`: that of UTC when it is midnight there, else that of the machine's own time zone. */
function dayOf(date: Date): string {
  const time = date.getTime();
  if (Number.isNaN(time)) return "Invalid Date";
  return isoDay(Math.floor((time % MS_PER_DAY === 0 ? time : time - date.getTimezoneOffset() * MS_PER_MINUTE) / MS_PER_DAY));
}

/** The text of a value; what holds none is blank, and an object or a function is refused. */
function cell(value: unknown, name: string, row: number): string {
  if (value === null || value === undefined || Number.isNaN(value)) return "";
  if (typeof value === "string") return MIDNIGHT.exec(value)?.[1] ?? value;
  if (typeof value === "number" || typeof value === "bigint") return String(value);
  if (typeof value === "boolean") return value ? "1" : "0";
  if (value instanceof Date) return dayOf(value);
  throw new TypeError(`mbt-mmm: "${name}" of row ${row} is neither text, a number, a boolean nor a date`);
}

const quoted = (text: string) => `"${text.replaceAll('"', '""')}"`;

/** `rows` as comma-separated UTF-8, a column for each name in the order they first appear; a row without a name is blank there. */
export function bytesOfRows(rows: readonly object[]): Uint8Array<ArrayBuffer> {
  const names = new Set<string>();
  rows.forEach((row, i) => {
    if (typeof row !== "object" || row === null || Array.isArray(row)) throw new TypeError(`mbt-mmm: row ${i + 1} is not an object of names and values`);
    for (const name of Object.keys(row)) names.add(name);
  });
  const header = [...names];
  const lines = rows.map((row, i) => header.map((name) => quoted(cell(Object.hasOwn(row, name) ? (row as Record<string, unknown>)[name] : null, name, i + 1))).join(","));
  return new TextEncoder().encode([header.map(quoted).join(","), ...lines].join("\n"));
}
