// Tables written for a spreadsheet (FORMATS.md "Tables written for a spreadsheet").

/** A cell that a spreadsheet would read as a formula starts with one of these (AGENTS.md §8.2). */
const FORMULA_START = /^[=+\-@\t\r]/;

function cell(v: string | number | null): string {
  if (v === null || (typeof v === "number" && !Number.isFinite(v))) return "";
  if (typeof v === "number") return String(v);
  const safe = FORMULA_START.test(v) ? `'${v}` : v;
  return /[",\r\n]/.test(safe) || safe !== safe.trim() ? `"${safe.replaceAll('"', '""')}"` : safe;
}

/**
 * CSV of `rows` for a spreadsheet: comma-separated, CRLF line ends, a byte-order mark so that
 * spreadsheets read it as UTF-8. Text that starts like a formula is prefixed with `'`; a number
 * that is not finite is an empty cell.
 */
export function toCsv(rows: (string | number | null)[][]): string {
  return "\uFEFF" + rows.map((row) => row.map(cell).join(",")).join("\r\n") + "\r\n";
}
