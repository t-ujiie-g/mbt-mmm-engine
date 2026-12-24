// A file read as CSV, its columns and splits, and the tables made from the sources of a project,
// through the engine's exports (docs/dev/FORMATS.md "Engine exports"): the packed layouts written
// and read in one place.
import { GRANULARITIES, INPUT_FLAGS, NATIONAL_ONLY, ROLES, bytes, cursor, f64s } from "./codes.mjs";
import { Packer, Unpacker, writeBytes } from "./host.mjs";

// The data rows `readCsv` returns as text when it is not told.
export const CSV_PREVIEW_ROWS = 20;

// Reads `bytes` (UTF-8) as CSV and keeps it; returns its shape, header and first `preview` rows.
export function readCsv(e, utf8, delimiter = null, preview = CSV_PREVIEW_ROWS) {
  writeBytes(e, utf8);
  const [d, rows, columns, skipped_lines, padded_rows, trimmed_rows] = f64s(e, e.mmm_read_csv(delimiter === null ? 0 : delimiter.codePointAt(0)));
  const u = new Unpacker(bytes(e, e.mmm_csv_rows(0, preview + 1)));
  const shown = u.list((row) => row.list((cell) => cell.string()));
  return { delimiter: String.fromCodePoint(d), rows, columns, skipped_lines, padded_rows, trimmed_rows, header: shown[0], preview: shown.slice(1) };
}

function badCells(r) {
  const bad_count = r.one();
  return { bad_count, bad_rows: Array.from(r.take(r.one())) };
}

// Column `column` of the kept file as numbers: NaN for a blank or a bad cell.
export function readNumbers(e, column) {
  const r = cursor(f64s(e, e.mmm_read_numbers(column)));
  return { values: r.take(r.one()), ...badCells(r) };
}

// Forgets the kept file.
export function dropCsv(e) {
  e.mmm_drop_csv();
}

// Column `column` of the kept file as dates.
export function readDates(e, column) {
  const r = cursor(f64s(e, e.mmm_read_dates(column)));
  const n = r.one();
  const kinds = Array.from(r.take(n), (k) => (k === 1 ? "month" : "day"));
  const days = Array.from(r.take(n));
  const bad = badCells(r);
  const g = r.one();
  return { kinds, days, ...bad, granularity: g < 0 ? null : GRANULARITIES[g] };
}

// Appends pairs of a name and the one it is put in.
function packPairs(p, pairs) {
  p.i32(pairs.length);
  for (const [name, target] of pairs) p.string(name).string(target);
  return p;
}

const packRows = (days, values, groups) => packPairs(new Packer().i32s(days).f64s(Array.from(values, (v) => v ?? NaN)), groups).bytes();

// The long rows of the kept file split by its column `column`, from their days and values.
export function split(e, column, days, values, groups = []) {
  writeBytes(e, packRows(days, values, groups));
  const u = new Unpacker(bytes(e, e.mmm_split(column)));
  const names = u.strings();
  const sortedDays = u.i32s();
  return { names, days: sortedDays, series: names.map(() => u.f64s()) };
}

// The geos of column `column` of the kept file in the order they appear, and the index of each data
// row's geo among them: the `geos` of a source of `prepareGeo`.
export function readGeos(e, column) {
  const u = new Unpacker(bytes(e, e.mmm_read_geos(column)));
  return { names: u.strings(), index: u.i32s() };
}

// The long rows of the kept file split by its column `column` and by its geo column `geoColumn`:
// per name its rows, one per day and geo (`geos` as `readGeos` gives them, a blank value NaN).
export function splitGeos(e, column, geoColumn, days, values, groups = []) {
  writeBytes(e, packRows(days, values, groups));
  const u = new Unpacker(bytes(e, e.mmm_split_geos(column, geoColumn)));
  const names = u.strings();
  const geos = u.strings();
  return { names, series: names.map(() => ({ days: u.i32s(), geos: { names: geos, index: u.i32s() }, values: u.f64s() })) };
}

// The distinct values of column `column` of the file read last, with the total of `values` over each.
export function splitValues(e, column, values) {
  writeBytes(e, new Packer().f64s(Array.from(values, (v) => v ?? NaN)).bytes());
  const u = new Unpacker(bytes(e, e.mmm_split_values(column)));
  const names = u.strings();
  return { names, totals: u.f64s() };
}

export function packSpec(spec) {
  const p = new Packer();
  putSpec(p, spec);
  return p.bytes();
}

function putSpec(p, spec) {
  p.i32(spec.sources.length);
  for (const s of spec.sources) {
    p.string(s.name).u8(ROLES.indexOf(s.role)).u8(GRANULARITIES.indexOf(s.granularity));
    p.i32s(s.days).f64s(Array.from(s.values, (v) => v ?? NaN));
  }
  p.i32(spec.channels.length);
  for (const c of spec.channels) {
    p.string(c.name).i32(c.spend.length);
    for (const s of c.spend) p.string(s);
    p.i32(c.media.length);
    for (const s of c.media) p.string(s);
    p.optionString(c.reach).optionString(c.frequency);
    p.string(c.kind).flag(c.outcome);
  }
  p.i32(spec.controls.length);
  for (const c of spec.controls) p.string(c.source).flag(c.mean).flag(c.search_volume);
  const mediators = spec.mediators ?? [];
  p.i32(mediators.length);
  for (const m of mediators) {
    p.string(m.source).flag(m.moved_by != null);
    if (m.moved_by != null) p.strings(m.moved_by);
  }
  p.i32(spec.intervals.length);
  for (const i of spec.intervals) {
    p.string(i.name).i32(i.ranges.length);
    i.ranges.forEach(([first, last]) => p.i32(first).i32(last));
  }
  p.flag(spec.kpi_outcome === true);
  p.flag(spec.daily === true);
}

// The packed input of mmm_prepare_geo: `packSpec`'s, then the `geos` of each source (null for a file
// without a geo column), the population table, the pairs of `groups` and `country`.
export function packGeoSpec(spec) {
  const p = new Packer();
  putSpec(p, spec);
  for (const { geos } of spec.sources) {
    p.flag(geos != null);
    if (geos != null) p.strings(geos.names).i32s(geos.index);
  }
  p.strings(spec.population.geos).f64s(Array.from(spec.population.values, (v) => v ?? NaN));
  packPairs(p, spec.groups);
  p.flag(spec.country === true);
  return p.bytes();
}

export function unpackPrepared(bytesOf) {
  const u = new Unpacker(bytesOf);
  const table = takePrepared(u);
  checkEnd(u);
  return table;
}

function checkEnd(u) {
  if (!u.atEnd) throw new Error("engine: the prepared table is longer than its layout");
}

function takePrepared(u) {
  return {
    period: GRANULARITIES[u.u8()],
    periods_per_year: u.f64(),
    starts: u.i32s(),
    kpi: u.f64s(),
    channels: u.list((c) => ({
      name: c.string(),
      variable: c.u8() === 1 ? "reach_frequency" : "media",
      effect: c.u8() === 1 ? "share" : "roi",
      spend: c.f64s(),
      media: c.f64s(),
      media_history: c.f64s(),
      ...(c.flag() ? { frequency: c.f64s(), frequency_history: c.f64s() } : { frequency: null, frequency_history: null }),
      flags: c.list((f) => {
        const flag = INPUT_FLAGS[f.u8()];
        if (flag === undefined) throw new Error("engine: an unknown flag in the prepared table");
        return flag;
      }),
      delivery_without_spend: c.i32s(),
      spend_without_delivery: c.i32s(),
    })),
    controls: u.list((c) => ({ name: c.string(), values: c.f64s() })),
    mediators: u.list((m) => ({ name: m.string(), values: m.f64s(), history: m.f64s(), moved_by: m.strings() })),
    left_out: u.strings(),
    dropped_days: u.list((d) => ({ source: d.string(), days: d.i32() })),
    spread: u.strings(),
    overlap_days: u.list((o) => ({ channel: o.string(), role: ROLES[o.u8()], days: o.i32() })),
  };
}

// The packed output of mmm_prepare_geo. In the table of a geo model the KPI is one row per geo, and
// every other series one row per geo or, when national, one series: as `build` takes them.
function unpackPreparedGeo(bytesOf) {
  const u = new Unpacker(bytesOf);
  const head = {
    geos: u.strings(),
    population: u.f64s(),
    ignored_population: u.strings(),
    ignored_population_count: u.i32(),
    absent_geos: u.list((a) => ({ source: a.string(), geos: a.strings() })),
  };
  const nationalOnly = u.i32s();
  const table = takePrepared(u);
  checkEnd(u);
  if (head.geos.length === 0) return { ...head, table };
  const rows = (series, national) => {
    if (series === null || national) return series;
    const n = series.length / head.geos.length;
    return head.geos.map((_, g) => series.slice(g * n, (g + 1) * n));
  };
  return {
    ...head,
    table: {
      ...table,
      kpi: rows(table.kpi, false),
      channels: table.channels.map((c, i) => {
        const national = nationalOnly.includes(i);
        return {
          ...c,
          spend: rows(c.spend, national),
          media: rows(c.media, national),
          media_history: rows(c.media_history, national),
          frequency: rows(c.frequency, national),
          frequency_history: rows(c.frequency_history, national),
          flags: national ? [...c.flags, NATIONAL_ONLY] : c.flags,
        };
      }),
      controls: table.controls.map((c) => ({ ...c, values: rows(c.values, c.values.length === table.starts.length) })),
      mediators: table.mediators.map((m) => {
        const national = m.values.length === table.starts.length;
        return { ...m, values: rows(m.values, national), history: rows(m.history, national) };
      }),
    },
  };
}

// The model's table from the sources of a project (FORMATS.md "Data preparation").
export function prepare(e, spec) {
  writeBytes(e, packSpec(spec));
  return unpackPrepared(bytes(e, e.mmm_prepare()));
}

// The table of a project with a geo column, that of a geo model or, for `country` or a single geo, the
// national one with no `geos` (FORMATS.md "Geography").
export function prepareGeo(e, spec) {
  writeBytes(e, packGeoSpec(spec));
  const found = unpackPreparedGeo(bytes(e, e.mmm_prepare_geo()));
  // The controls of the project come first in the table, in its order; the declared periods follow.
  if (found.geos.length > 0) found.table.controls.forEach((c, k) => (c.mean = spec.controls[k]?.mean ?? false));
  return found;
}
