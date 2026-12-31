// Rows of JSON as the text the engine's reader of tables takes (FORMATS.md "Rows").
import { EngineError } from "./client.ts";
import { isoDay, MS_PER_DAY } from "./days.ts";
import { LIMITS } from "./limits.ts";
import type { CsvErrorKind } from "./types.ts";

const MS_PER_MINUTE = 60_000;
/** A day written with the time 0:00, as `JSON.stringify` writes a `Date` at midnight. */
const MIDNIGHT = /^(\d{4}-\d{2}-\d{2})T00:00(?::00(?:\.0+)?)?(?:Z|[+-]\d{2}:?\d{2})?$/;

/**
 * The day of `date`: that of UTC when it is midnight there, else that of the machine's own time zone,
 * a minute late, since readers of Excel files may give a day some seconds before its local midnight.
 */
function dayOf(date: Date): string {
  const time = date.getTime();
  if (Number.isNaN(time)) return "Invalid Date";
  return isoDay(Math.floor((time % MS_PER_DAY === 0 ? time : time - (date.getTimezoneOffset() - 1) * MS_PER_MINUTE) / MS_PER_DAY));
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

/** Refused as the engine refuses a file of that shape, before the text is made. */
function refuse(kind: CsvErrorKind, line: number): never {
  throw new EngineError(`engine: csv (${kind})`, "csv", { kind, line });
}

/** The names of the columns, in the order they first appear. */
function namesOf(rows: readonly object[]): string[] {
  if (rows.length + 1 > LIMITS.rows) refuse("too_many_rows", LIMITS.rows + 1);
  const names = new Set<string>();
  rows.forEach((row, i) => {
    if (typeof row !== "object" || row === null || Array.isArray(row)) throw new TypeError(`mbt-mmm: row ${i + 1} is not an object of names and values`);
    for (const name of Object.keys(row)) names.add(name);
    if (names.size > LIMITS.columns) refuse("too_many_columns", i + 2);
  });
  if (rows.length * names.size > LIMITS.cells) refuse("too_many_cells", -1);
  return [...names];
}

/** `rows` as comma-separated UTF-8 with a header; a row without a name is blank there. */
export function bytesOfRows(rows: readonly object[]): Uint8Array<ArrayBuffer> {
  const names = namesOf(rows);
  const lines = [names.map(quoted).join(",")];
  let length = lines[0].length;
  rows.forEach((row, i) => {
    const line = names.map((name) => quoted(cell(Object.hasOwn(row, name) ? (row as Record<string, unknown>)[name] : null, name, i + 1))).join(",");
    length += line.length + 1;
    if (length > LIMITS.fileBytes) refuse("too_large", -1);
    lines.push(line);
  });
  return new TextEncoder().encode(lines.join("\n"));
}
