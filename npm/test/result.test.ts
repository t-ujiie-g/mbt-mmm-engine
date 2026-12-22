import assert from "node:assert/strict";
import { test } from "node:test";
import { channelTable, MAX_RESULT_BYTES, readResultFile, resultFile, resultFileText, toCsv, type ResultSource } from "../src/result.ts";
import type { GeoModel, Model, PreparedGeoTable, Results, Summary } from "../src/types.ts";
import { MAX_CHAINS } from "../src/settings.ts";
import { FormatError, toJson } from "../src/validate.ts";

const s = (mean: number, spread = 0.25): Summary => ({ mean, q05: mean * (1 - spread), q50: mean, q95: mean * (1 + spread) });
const NAN: Summary = { mean: NaN, q05: NaN, q50: NaN, q95: NaN };
const PRIORS = { roi_mu: 0.2, roi_sd: 0.9, share_a: 1, share_b: 1, alpha_a: 1, alpha_b: 3, ec_mu: 0, ec_sd: 1, slope_mu: 0, slope_sd: 1 };

// Three channels: two with spend, one (reach and frequency, a share of the KPI) without.
const MODEL: Model = {
  kpi: [100, 120, 110, 130],
  controls: [],
  channels: [
    { name: "検索", variable: "media", effect: "roi", spend: [10, 10, 10, 10], media: [1, 1, 1, 1], frequency: null, priors: PRIORS },
    { name: "=HYPERLINK(1)", variable: "media", effect: "roi", spend: [0, 20, 20, 0], media: [0, 2, 2, 0], frequency: null },
    { name: "PR", variable: "reach_frequency", effect: "share", spend: [0, 0, 0, 0], media: [5, 5, 5, 5], frequency: [2, 2, 2, 2] },
  ],
  periodsPerYear: 52,
  config: { n_knots: 1, fourier_order: 2, period: 52, max_lag: 4 },
  kpiValue: 3,
};

function channel(name: string, contribution: number, roi: Summary, i: number) {
  return {
    name,
    contribution: s(contribution),
    roi,
    share: s(contribution / 460),
    marginal_roi: Number.isNaN(roi.mean) ? NAN : s(roi.mean / 2),
    response_curve: [s(0), s(contribution * 0.6), s(contribution), s(contribution * 1.3)],
    reliability: {
      label: (["high", "medium", "low"] as const)[i],
      flags: i === 2 ? (["prior_dominated", "wide_interval"] as const).slice() : [],
      contraction: 0.4 + i / 10,
      interval_ratio: 0.5,
      rhat: 1.01,
      ess_bulk: 900,
      active_periods: 4 - i,
      variation: 0.3,
      max_correlation: 0.2,
      max_correlation_with: (i + 1) % 3,
    },
  };
}

// The KPI-unit amounts of a run, every one multiplied by `k`.
function resultsAt(k: number): Results {
  return {
    multipliers: [0, 0.5, 1, 1.5],
    baseline: MODEL.kpi.map((y) => s(0.8 * y * k)),
    contributions: [
      [s(10 * k), s(10 * k), s(10 * k), s(10 * k)],
      [s(0), s(30 * k), s(30 * k), s(0)],
      [s(5 * k), s(5 * k), s(5 * k), s(5 * k)],
    ],
    baseline_share: s(0.6),
    channels: [channel("検索", 40 * k, s(3 * 3 * k), 0), channel("=HYPERLINK(1)", 60 * k, s(3 * 1.5 * k), 1), channel("PR", 20 * k, NAN, 2)].map((c) => ({
      ...c,
      response_curve: c.response_curve.map((x) => ({ ...x })),
    })),
    run: { data_level: "medium", points_per_effect: 2.5, divergent: 1, draws: 4000, flags: ["divergent_transitions"], kpi_like_controls: [] },
  };
}

const TABLE = {
  period: "week" as const,
  periods_per_year: 52,
  starts: [20454, 20461, 20468, 20475],
  kpi: MODEL.kpi as number[],
  channels: [],
  controls: [],
  left_out: [],
  dropped_days: [],
  spread: [],
  overlap_days: [],
};
const SAMPLER = { seed: 7, chains: 4, warmup: 1000, draws: 1000, targetAccept: 0.99, multipliers: [0, 0.5, 1, 1.5] };
const source = (k: number, model: Model = MODEL): ResultSource => ({
  model: { ...model, kpi: Array.from(model.kpi, (y) => y * k) },
  results: resultsAt(k),
  sampler: SAMPLER,
  engine: "0.0.1",
  table: TABLE,
});

// Every path of keys in `value`, lists collapsed.
function paths(value: unknown, at = ""): string[] {
  if (Array.isArray(value)) return [...new Set(value.flatMap((v) => paths(v, `${at}[]`)))];
  if (typeof value === "object" && value !== null) return Object.entries(value).flatMap(([k, v]) => paths(v, at ? `${at}.${k}` : k));
  return [at];
}

test("the index file is the same when every amount of KPI is multiplied by k: it cannot be worked back to the KPI", () => {
  const index = resultFile(source(1), "index");
  // Powers of two, so that the ratios are the same to the last bit.
  for (const k of [4, 0.5, 2 ** 20]) assert.deepEqual(resultFile(source(k), "index"), index, `k = ${k}`);
  assert.equal(index.amounts, null);
  // The amounts level does change with k: it carries the amounts.
  assert.notDeepEqual(resultFile(source(4), "amounts"), resultFile(source(1), "amounts"));
});

test("the index file holds these fields and no other: a new one is checked against the back-calculation first", () => {
  const index = resultFile(source(1), "index");
  assert.deepEqual(paths(index).sort(), [
    "amounts",
    "channels[].effect",
    "channels[].media_share.mean",
    "channels[].media_share.q05",
    "channels[].media_share.q50",
    "channels[].media_share.q95",
    "channels[].name",
    "channels[].reliability.active_periods",
    "channels[].reliability.contraction",
    "channels[].reliability.ess_bulk",
    "channels[].reliability.flags[]",
    "channels[].reliability.interval_ratio",
    "channels[].reliability.label",
    "channels[].reliability.max_correlation",
    "channels[].reliability.max_correlation_with",
    "channels[].reliability.rhat",
    "channels[].reliability.variation",
    "channels[].response_curve[].mean",
    "channels[].response_curve[].q05",
    "channels[].response_curve[].q50",
    "channels[].response_curve[].q95",
    "channels[].roi_index.mean",
    "channels[].roi_index.q05",
    "channels[].roi_index.q50",
    "channels[].roi_index.q95",
    "channels[].variable",
    "engine",
    "format",
    "level",
    "multipliers[]",
    "periods.count",
    "periods.first",
    "periods.granularity",
    "periods.last",
    "run.data_level",
    "run.divergent",
    "run.draws",
    "run.flags[]",
    "run.points_per_effect",
    "settings.config.fourier_order",
    "settings.config.max_lag",
    "settings.config.n_knots",
    "settings.config.period",
    "settings.sampler.chains",
    "settings.sampler.draws",
    "settings.sampler.multipliers[]",
    "settings.sampler.seed",
    "settings.sampler.targetAccept",
    "settings.sampler.warmup",
    "version",
  ]);
  // The priors a client set (ROI priors are in currency) travel at the amounts level only.
  assert.equal(JSON.stringify(index).includes("roi_mu"), false);
  assert.deepEqual(resultFile(source(1), "amounts").amounts?.channels[0].priors, MODEL.channels[0].priors);
});

test("the file of a geo model is that of the country's series, at both levels: nothing of a geo is in it", () => {
  // The series of MODEL shared out between two geos, a quarter to the first; the third channel stays national.
  const share = (series: ArrayLike<number>) => [0.25, 0.75].map((w) => Array.from(series, (v) => v * w));
  const model: GeoModel = {
    ...MODEL,
    kpi: share(MODEL.kpi),
    population: [987_654, 123_457],
    channels: MODEL.channels.map((c, i) => (i === 2 ? { ...c, flags: ["national_only"] } : { ...c, spend: share(c.spend), media: share(c.media) })),
  };
  const table: PreparedGeoTable = { ...TABLE, geos: ["北海道", "__proto__"], population: model.population, kpi: share(MODEL.kpi) };
  for (const level of ["index", "amounts"] as const) {
    const file = resultFile({ ...source(1), model, table }, level);
    assert.deepEqual(file, resultFile(source(1), level));
    const text = resultFileText(file);
    for (const word of ["北海道", "__proto__", "987654", "123457", "geo", "population", "national"]) assert.equal(text.includes(word), false, word);
    assert.deepEqual(readResultFile(new TextEncoder().encode(text)), file);
  }
});

test("ROI indices average 100 over the spend, media shares sum to 1, curves are 1 at the present spend", () => {
  const file = resultFile(source(1), "index");
  const spend = [40, 40];
  const weighted = (spend[0] * file.channels[0].roi_index.mean + spend[1] * file.channels[1].roi_index.mean) / (spend[0] + spend[1]);
  assert.ok(Math.abs(weighted - 100) < 1e-12);
  // ROI 9 and 4.5 over equal spend: indices 133.3 and 66.7; their 5% and 95% points are divided by the same constant.
  assert.ok(Math.abs(file.channels[0].roi_index.mean - 1200 / 9) < 1e-9);
  assert.ok(Math.abs(file.channels[0].roi_index.q05 / file.channels[0].roi_index.mean - 0.75) < 1e-12);
  assert.ok(Number.isNaN(file.channels[2].roi_index.mean));
  assert.ok(Math.abs(file.channels.reduce((a, c) => a + c.media_share.mean, 0) - 1) < 1e-12);
  for (const c of file.channels) assert.equal(c.response_curve[2].mean, 1);
  assert.deepEqual(file.periods, { granularity: "week", first: "2026-01-01", last: "2026-01-22", count: 4 });
  // Every channel keeps its label.
  assert.deepEqual(file.channels.map((c) => c.reliability.label), ["high", "medium", "low"]);
});

test("the amounts level adds amounts in currency and the baseline share", () => {
  const { amounts } = resultFile(source(1), "amounts");
  assert.ok(amounts !== null);
  assert.equal(amounts.kpi_value, 3);
  assert.deepEqual(amounts.channels.map((c) => c.spend), [40, 40, 0]);
  assert.equal(amounts.channels[0].contribution.mean, 120);
  assert.equal(amounts.channels[0].roi.mean, 9);
  const baseline = 0.8 * 460;
  assert.ok(Math.abs(amounts.baseline_share - baseline / (baseline + 120)) < 1e-12);
});

test("a result file reads back as it was written, NaN included", () => {
  for (const level of ["index", "amounts"] as const) {
    const file = resultFile(source(1), level);
    const text = resultFileText(file);
    assert.ok(text.includes('"level": "' + level + '"'));
    assert.deepEqual(readResultFile(new TextEncoder().encode(text)), file);
  }
  // The text is the file's JSON with NaN as null, indented by two spaces.
  for (const level of ["index", "amounts"] as const) {
    const file = resultFile(source(1), level);
    assert.equal(resultFileText(file), JSON.stringify(JSON.parse(toJson(file)), null, 2) + "\n");
  }
  // A config with a seasonal prior keeps it; one without it reads back without it.
  const seasonal = resultFile(source(1, { ...MODEL, config: { ...MODEL.config!, season_sd: 0.5, season_power: 1, group_rho: 0.5, first_weekday: 3 } }), "index");
  assert.deepEqual(readResultFile(new TextEncoder().encode(resultFileText(seasonal))), seasonal);
  assert.equal("season_sd" in (resultFile(source(1), "index").settings.config ?? {}), false);
  // Without a table the dates are unknown.
  assert.deepEqual(resultFile({ ...source(1), table: null }, "index").periods, { granularity: null, first: null, last: null, count: 4 });
});

test("a result file from elsewhere that departs from the format is refused whole", () => {
  const good = JSON.parse(resultFileText(resultFile(source(1), "index"))) as Record<string, any>;
  const read = (value: unknown) => readResultFile(new TextEncoder().encode(typeof value === "string" ? value : JSON.stringify(value)));
  const broken: [string, unknown][] = [
    ["format", { ...good, format: "other" }],
    ["version", { ...good, version: 2 }],
    ["level", { ...good, level: "everything" }],
    ["amounts in an index file", { ...good, amounts: { kpi_value: 1 } }],
    ["a curve of another length", { ...good, channels: [{ ...good.channels[0], response_curve: [] }] }],
    ["an unknown flag", { ...good, run: { ...good.run, flags: ["leaked"] } }],
    ["a label that is not a level", { ...good, channels: [{ ...good.channels[0], reliability: { ...good.channels[0].reliability, label: "great" } }] }],
    ["a date that is not a date", { ...good, periods: { ...good.periods, first: "<script>" } }],
    ["a day that is not in the calendar", { ...good, periods: { ...good.periods, last: "2026-02-30" } }],
    ["a month 13", { ...good, periods: { ...good.periods, first: "2026-13-01" } }],
    ["a first day after the last", { ...good, periods: { ...good.periods, first: "2026-02-01", last: "2026-01-22" } }],
    ["a missing count", { ...good, periods: { ...good.periods, count: 0 } }],
    ["a channel name twice", { ...good, channels: [good.channels[0], good.channels[0], good.channels[2]] }],
    ["multipliers out of order", { ...good, multipliers: [...good.multipliers].reverse() }],
    ["a multiplier twice", { ...good, multipliers: good.multipliers.map((m: number, i: number) => (i === 1 ? good.multipliers[0] : m)) }],
    ["more chains than a run may have", { ...good, settings: { ...good.settings, sampler: { ...good.settings.sampler, chains: MAX_CHAINS + 1 } } }],
    ["sampler multipliers out of order", { ...good, settings: { ...good.settings, sampler: { ...good.settings.sampler, multipliers: [1, 0] } } }],
    ["a target acceptance of 1", { ...good, settings: { ...good.settings, sampler: { ...good.settings.sampler, targetAccept: 1 } } }],
    ["a correlation of groups that is not a number", { ...good, settings: { ...good.settings, config: { ...good.settings.config, group_rho: null } } }],
    ["a seasonal prior that is not a number", { ...good, settings: { ...good.settings, config: { ...good.settings.config, season_sd: "5" } } }],
    ["a seasonal prior of width 0", { ...good, settings: { ...good.settings, config: { ...good.settings.config, season_sd: 0 } } }],
    ["a seasonal prior that grows with the order", { ...good, settings: { ...good.settings, config: { ...good.settings.config, season_power: -1 } } }],
    ["a correlation of groups of 1", { ...good, settings: { ...good.settings, config: { ...good.settings.config, group_rho: 1 } } }],
    ["more seasonal columns than periods", { ...good, settings: { ...good.settings, config: { ...good.settings.config, fourier_order: 3 } } }],
    ["a seasonal order that would fill the memory", { ...good, settings: { ...good.settings, config: { ...good.settings.config, fourier_order: 1e7 } } }],
    ["more knots than periods", { ...good, settings: { ...good.settings, config: { ...good.settings.config, n_knots: 5 } } }],
    ["a day of the week past Sunday", { ...good, settings: { ...good.settings, config: { ...good.settings.config, first_weekday: 7 } } }],
    ["a day of the week below -1", { ...good, settings: { ...good.settings, config: { ...good.settings.config, first_weekday: -2 } } }],
    ["a fractional day of the week", { ...good, settings: { ...good.settings, config: { ...good.settings.config, first_weekday: 1.5 } } }],
    ["a carryover longer than the data", { ...good, settings: { ...good.settings, config: { ...good.settings.config, max_lag: 5 } } }],
    ["a fractional warm-up", { ...good, settings: { ...good.settings, sampler: { ...good.settings.sampler, warmup: 1.5 } } }],
    ["__proto__", '{"__proto__": {"polluted": true}}'],
    ["not JSON", "{"],
    ["a list", "[]"],
  ];
  for (const [why, value] of broken) assert.throws(() => read(value), FormatError, why);
  // The amounts are of the channels, in their order.
  const amounts = JSON.parse(resultFileText(resultFile(source(1), "amounts"))) as Record<string, any>;
  const swapped = [amounts.amounts.channels[1], amounts.amounts.channels[0], amounts.amounts.channels[2]];
  assert.doesNotThrow(() => read(amounts));
  assert.throws(() => read({ ...amounts, amounts: { ...amounts.amounts, channels: swapped } }), FormatError, "amounts in another order");
  assert.throws(() => readResultFile(Uint8Array.from([0xff, 0xfe, 0x00])), FormatError);
  assert.throws(() => readResultFile({ length: MAX_RESULT_BYTES + 1 } as Uint8Array), /over 16 MiB/);
  // A file of one period, or with one end of its periods unknown, reads back.
  assert.doesNotThrow(() => read({ ...good, periods: { ...good.periods, first: "2024-02-29", last: "2024-02-29" } }));
  assert.doesNotThrow(() => read({ ...good, periods: { ...good.periods, first: null } }));
  // Nothing polluted the prototype.
  assert.equal(({} as Record<string, unknown>).polluted, undefined);
});

test("tables for a spreadsheet keep names that start like formulas from being read as formulas", () => {
  const csv = toCsv([
    ["name", "value"],
    ["=SUM(A1)", -1.5],
    ["+1", NaN],
    ["@x", 2],
    ["-y", null],
    ["\tz", 0],
    ['a,"b"', 1e-7],
    [" padded", 3],
    ["改行\nあり", 4],
  ]);
  assert.equal(
    csv,
    "﻿name,value\r\n'=SUM(A1),-1.5\r\n'+1,\r\n'@x,2\r\n'-y,\r\n'\tz,0\r\n\"a,\"\"b\"\"\",1e-7\r\n\" padded\",3\r\n\"改行\nあり\",4\r\n",
  );
  const rows = channelTable(resultFile(source(1), "amounts"));
  assert.equal(rows.length, 4);
  assert.deepEqual(rows[0].slice(0, 4), ["channel", "label", "flags", "roi_index_mean"]);
  assert.equal(rows[0].length, 3 + 8 + 1 + 12);
  assert.deepEqual(rows[3].slice(0, 3), ["PR", "low", "prior_dominated wide_interval"]);
  assert.ok(toCsv(rows).includes("\r\n'=HYPERLINK(1),medium,"));
  assert.equal(channelTable(resultFile(source(1), "index"))[0].length, 11);
});
