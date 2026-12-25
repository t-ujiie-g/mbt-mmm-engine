// The candidate rules of `seasonal_overlap` on runs already kept: no trial is run here.
//   node bench/decisions/season_overlap.mjs
import { effectiveGeos, inputFlags, resultFlags } from "../lib/geo_labels.mjs";
import { readResult, writeResult } from "../lib/results.mjs";
import { quantile, round3, share } from "../lib/stats.mjs";
import { DEFINITIONS, judged, labelRule, trialData } from "../lib/trials.mjs";

const { label, ratioLow, thresholds: T } = labelRule();
const FLAG = "seasonal_overlap";
const OVERSTATED = 1.5;

// The thresholds were chosen on the first runs, and the rules then tried on the second.
const RUNS = {
  chosen_on: { geo: ["geo_labels", "geo_labels_confirm"], weekly: ["labels-seeds-5-9"] },
  tried_on: { geo: ["geo_labels_season"], weekly: ["labels-seeds-10-14"] },
};

const shares = (r, channel) => r.calendar_share >= channel && r.kpi_calendar_share >= T.kpi_season_share;
const RULES = {
  none: { says: "no flag", overlaps: () => false },
  before: { says: "both calendar shares at least 0.4 (0.1.0)", overlaps: (r) => shares(r, 0.4) },
  correlation: { says: "the season correlation at least 0.4", overlaps: (r) => r.season_correlation >= 0.4 },
  before_or_correlation: { says: "either of the two above", overlaps: (r) => shares(r, 0.4) || r.season_correlation >= 0.4 },
  adopted: { says: "MODEL.md's: the channel's calendar share at least 0.6 and the KPI's 0.4, or the season correlation at least 0.4", overlaps: (r) => shares(r, T.channel_season_share) || r.season_correlation >= T.season_correlation },
  adopted_correlation_0_3: { says: "the same with the season correlation at least 0.3", overlaps: (r) => shares(r, T.channel_season_share) || r.season_correlation >= 0.3 },
  adopted_correlation_0_5: { says: "the same with the season correlation at least 0.5", overlaps: (r) => shares(r, T.channel_season_share) || r.season_correlation >= 0.5 },
};

// What the rules read of a channel; not a number below two years of data, where no rule applies.
function seasonOf(seasons, trial, i) {
  const { kpi_calendar_share, channels } = seasons[trial];
  return { kpi_calendar_share: kpi_calendar_share ?? NaN, calendar_share: channels[i].calendar_share ?? NaN, season_correlation: channels[i].season_correlation ?? NaN };
}

const seedsOf = (runs) => {
  const seeds = runs.map((t) => Number(t.name.split("_").pop()));
  return [Math.min(...seeds), Math.max(...seeds)];
};
const seasonsOf = (trials, [first, last]) => trialData("seasons", "--trials", trials, "--first", first, "--count", last - first + 1);

// A channel of a geo trial under the geo and under the national model, its flags but this one.
function geoRows(name) {
  const { runs, sampler } = readResult(name);
  const seasons = seasonsOf("geo", seedsOf(runs));
  const draws = sampler.chains * sampler.draws;
  return runs.flatMap((t) =>
    t.channels.flatMap((_, i) => {
      const local = t.inputs.channels[i].local_share;
      const row = (which, reading, geos, extra) => {
        const c = t[which].channels[i];
        const flags = [...inputFlags(T, t, i, reading).filter((f) => f !== FLAG), ...resultFlags(T, t[which].run, c, draws), ...extra];
        const points = (t.weeks * (1 + (geos - 1) * local)) / (t.channels.length + t.base_columns);
        return { which, kind: t.kind, channel: t.channels[i], level: points < ratioLow ? "low" : "high", flags, over: c.roi.q50 / t.true.roi[i], ...judged(t.true.roi[i], c.roi), ...seasonOf(seasons, t.name, i) };
      };
      return [row("geo", "local_variation", effectiveGeos(t.population), local < T.min_local_share ? ["no_geo_variation"] : []), row("national", "national", 1, [])];
    }),
  );
}

function weeklyRows(name) {
  const { runs } = readResult(name);
  const seasons = seasonsOf("weekly", seedsOf(runs));
  return runs.flatMap((t) =>
    t.channels.map((c, i) => ({ which: "weekly", kind: t.kind, channel: c.name, level: t.run.data_level, flags: c.flags.filter((f) => f !== FLAG), over: c.roi.q50 / c.true_roi, ...judged(c.true_roi, c.roi), ...seasonOf(seasons, t.name, i) })),
  );
}

function scored(rows, overlaps) {
  const labelled = rows.map((r) => ({ ...r, label: label(r.level, overlaps(r) ? [...r.flags, FLAG] : r.flags) }));
  const among = (keep) => {
    const kept = labelled.filter((r) => keep(r.label));
    const missed = kept.filter((r) => r.missed).length;
    return { n: kept.length, missed, share: share(missed, kept.length), overstated: kept.filter((r) => r.over > OVERSTATED).length, right: kept.filter((r) => r.right).length };
  };
  return { high: among((l) => l === "high"), high_or_medium: among((l) => l !== "low") };
}

// The season correlation by kind of trial and channel: its smallest, median and largest.
function correlationsOf(rows) {
  const by = {};
  for (const r of rows.filter((r) => !Number.isNaN(r.season_correlation))) ((by[r.kind] ??= {})[r.channel] ??= []).push(r.season_correlation);
  const range = (values) => {
    const sorted = values.sort((a, b) => a - b);
    return [0, 0.5, 1].map((q) => round3(quantile(sorted, q)));
  };
  return Object.fromEntries(Object.entries(by).map(([kind, channels]) => [kind, Object.fromEntries(Object.entries(channels).map(([c, v]) => [c, range(v)]))]));
}

const results = {};
const everyRow = [];
for (const [set, names] of Object.entries(RUNS)) {
  const rows = [...names.geo.flatMap(geoRows), ...names.weekly.flatMap(weeklyRows)];
  everyRow.push(...rows);
  results[set] = {};
  for (const which of ["geo", "national", "weekly"]) {
    const kept = rows.filter((r) => r.which === which);
    results[set][which] = { channels: kept.length, right: kept.filter((r) => r.right).length, rules: Object.fromEntries(Object.entries(RULES).map(([name, { overlaps }]) => [name, scored(kept, overlaps)])) };
    for (const [name, { high, high_or_medium: both }] of Object.entries(results[set][which].rules)) {
      const line = (s) => `${s.missed}/${s.n} missed (${round3(100 * s.share)}%), ${s.overstated} overstated, ${s.right} right`;
      console.log(`${set} ${which} ${name}: high ${line(high)} | high or medium ${line(both)}`);
    }
  }
}
const correlations = { geo: correlationsOf(everyRow.filter((r) => r.which === "national")), weekly: correlationsOf(everyRow.filter((r) => r.which === "weekly")) };
const byChance = trialData("seasons-by-chance");
console.log(correlations, byChance);
writeResult("season_overlap", {
  runs: RUNS,
  definitions: { missed: DEFINITIONS.missed, right: DEFINITIONS.right, overstated: `the median more than ${OVERSTATED} times the true ROI` },
  models: { geo: "the geo trials under the geo model", national: "the same trials summed to the country, under the national model", weekly: "the weekly and monthly trials of trials.py" },
  rules: Object.fromEntries(Object.entries(RULES).map(([name, { says }]) => [name, says])),
  results,
  season_correlations: { says: "smallest, median and largest, by kind of trial and channel", ...correlations },
  raised_by_chance: byChance,
});
