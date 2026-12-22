// The candidate rules of the labels of a geo model on the trials geo_labels.mjs kept: every
// combination of the candidates below, all of them written, none chosen.
//   node bench/decisions/geo_labels_report.mjs [--confirm]   (on the trials of new seeds, geo_labels_confirm.json)
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { flag } from "../lib/args.mjs";
import { root } from "../lib/repo.mjs";
import { writeResult } from "../lib/results.mjs";
import { median, quantile, round3, share, sum } from "../lib/stats.mjs";
import { DEFINITIONS, judged, labelRule, rates } from "../lib/trials.mjs";

const kept = (name) => {
  const file = join(root, "bench/results", `${name}.json`);
  return existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : null;
};
const TRIALS = flag("--confirm") ? "geo_labels_confirm" : "geo_labels";
const { runs, sampler, measured, engine_commit } = kept(TRIALS);
const rule = labelRule();
const T = rule.thresholds;
// A channel whose variation within the geos is less than this apart from the other geos' has none
// of its own; from LOCAL on, the `local` reading of the input flags lets the geos tell it apart.
const NO_LOCAL = 0.05;
const LOCAL = 0.5;

// The number of geos that count when they are weighed by population.
const effectiveGeos = (population) => sum(population) ** 2 / sum(population.map((p) => p * p));

const CANDIDATES = {
  volume: {
    national: "T / (C + K), as a national run",
    geo_points: "G T / the number of parameters of the geo model",
    effective: "per channel, T (1 + (G_eff - 1) local_share) / (C + K), G_eff = (sum pop)^2 / sum pop^2",
    pooled: "G T / ((G - 1) + K + C), the ratio Meridian's EDA reports, K with the seasonal columns it does not have",
    pooled_knots: "G T / ((G - 1) + n_knots + C), the same with the knots alone, as Meridian writes it",
    none: "no rule on the volume",
  },
  national_only: {
    none: "no flag",
    national: "a channel given as one national series is at most medium",
    no_local: "a channel without variation of its own between the geos (national, or in proportion to the population) is at most medium",
  },
  few_geos: { none: "no flag", at_most_2: "at most medium with 2 geos", at_most_3: "at most medium with 3 geos or fewer" },
  inputs: {
    national: "the flags of the inputs read on the national series",
    per_geo: "the same thresholds on the per-capita series pooled within the geos",
    local: "read on the national series, but not raised for a channel whose local_share is at least 0.5",
    local_variation: "read on the national series, but low_variation not raised for such a channel (added after the results of the others were seen)",
  },
};

const POINTS = {
  national: (t) => t.weeks / (t.channels.length + t.base_columns),
  geo_points: (t) => (t.geos * t.weeks) / t.geo.run.params,
  effective: (t, i) => (t.weeks * (1 + (effectiveGeos(t.population) - 1) * t.inputs.channels[i].local_share)) / (t.channels.length + t.base_columns),
  pooled: (t) => (t.geos * t.weeks) / (t.geos - 1 + t.base_columns + t.channels.length),
  pooled_knots: (t) => (t.geos * t.weeks) / (t.geos - 1 + Math.floor(t.weeks / 52) + 1 + t.channels.length),
  none: () => Infinity,
};

function inputFlags(t, i, reading) {
  const c = t.inputs.channels[i];
  const geo = reading === "per_geo";
  if (reading === "local" && c.local_share >= LOCAL) return [];
  const flags = [];
  if ((geo ? c.geo_active_periods : c.active_periods) < T.min_active_periods) flags.push("few_active_periods");
  const varies = reading === "local_variation" && c.local_share >= LOCAL;
  if ((geo ? c.geo_variation : c.variation) < T.min_variation && !varies) flags.push("low_variation");
  if ((geo ? c.geo_max_correlation : c.max_correlation) > T.max_correlation) flags.push("collinear");
  const kpi = geo ? t.inputs.geo_kpi_calendar_share : t.inputs.kpi_calendar_share;
  if ((geo ? c.geo_calendar_share : c.calendar_share) >= T.season_overlap && kpi >= T.season_overlap) flags.push("seasonal_overlap");
  return flags;
}

function resultFlags(run, c, draws = sampler.chains * sampler.draws) {
  const flags = [];
  if (c.contraction < T.min_contraction) flags.push("prior_dominated");
  if (c.interval_ratio > T.interval_low) flags.push("wide_interval");
  else if (c.interval_ratio > T.interval_medium) flags.push("moderate_interval");
  if (!(c.rhat <= T.max_rhat && c.ess_bulk >= T.min_ess)) flags.push("not_converged");
  if (c.share_median < T.min_effect_share) flags.push("small_effect");
  if (run.baseline_share_median < 0) flags.push("negative_baseline");
  if (run.divergent > 0) flags.push("divergent_transitions");
  if (run.divergent >= T.max_divergent_share * draws) flags.push("many_divergent_transitions");
  return flags;
}

function geoLabel(t, i, r) {
  const flags = [...inputFlags(t, i, r.inputs), ...resultFlags(t.geo.run, t.geo.channels[i])];
  const national = t.channels[i] === "tv";
  if ((r.national_only === "national" && national) || (r.national_only === "no_local" && t.inputs.channels[i].local_share < NO_LOCAL)) flags.push("national_only");
  if ((r.few_geos === "at_most_2" && t.geos <= 2) || (r.few_geos === "at_most_3" && t.geos <= 3)) flags.push("few_geos");
  return rule.label(POINTS[r.volume](t, i) < rule.ratioLow ? "low" : "high", flags);
}

const rows = runs.flatMap((t) =>
  t.channels.map((channel, i) => {
    const truth = t.true.roi[i];
    const of = (run) => ({ ...run.channels[i], ...judged(truth, run.channels[i].roi), off: Math.log(run.channels[i].roi.q50 / truth), flags: resultFlags(run.run, run.channels[i]) });
    return { t, i, channel, truth, local_share: t.inputs.channels[i].local_share, geo: of(t.geo), national: of(t.national) };
  }),
);

// The flags made here from the draws and the inputs are the engine's own on the national runs.
for (const r of rows) {
  const flags = [...inputFlags(r.t, r.i, "national"), ...r.national.flags].sort().join();
  const label = rule.label(POINTS.national(r.t) < rule.ratioLow ? "low" : "high", flags === "" ? [] : flags.split(","));
  if (flags !== [...r.national.engine_flags].sort().join() || label !== r.national.engine_label) throw new Error(`${r.t.name} ${r.channel}: ${flags} ${label}, the engine has ${r.national.engine_flags} ${r.national.engine_label}`);
}

// Wilson's 95% interval of `k` of `n`, and the 95% interval over trials drawn again with
// replacement, since the four channels of a trial share its noise.
function wilson(k, n) {
  if (n === 0) return null;
  const z = 1.96;
  const centre = (k / n + (z * z) / (2 * n)) / (1 + (z * z) / n);
  const half = (z / (1 + (z * z) / n)) * Math.sqrt(((k / n) * (1 - k / n)) / n + (z * z) / (4 * n * n));
  return [round3(Math.max(0, centre - half)), round3(Math.min(1, centre + half))];
}
function byTrial(counts) {
  let state = 1;
  const random = () => (state = (state * 48271) % 2147483647) / 2147483647;
  const shares = [];
  for (let b = 0; b < 1000; b++) {
    let k = 0;
    let n = 0;
    for (let j = 0; j < counts.length; j++) {
      const c = counts[Math.floor(random() * counts.length)];
      k += c[0];
      n += c[1];
    }
    if (n > 0) shares.push(k / n);
  }
  shares.sort((a, b) => a - b);
  return shares.length === 0 ? null : [round3(quantile(shares, 0.025)), round3(quantile(shares, 0.975))];
}

// What a labelling did: counts beside every share. `missed` is the bar of the labels so far
// (high at most 15%, high and medium at most 25%).
function scored(labelled) {
  const among = (keep) => {
    const kept = labelled.filter((r) => keep(r.label));
    const missed = kept.filter((r) => r.missed).length;
    const perTrial = new Map();
    for (const r of labelled) {
      const c = perTrial.get(r.trial) ?? [0, 0];
      if (keep(r.label)) c[1]++;
      if (keep(r.label) && r.missed) c[0]++;
      perTrial.set(r.trial, c);
    }
    return { n: kept.length, missed, share: share(missed, kept.length), wilson_95: wilson(missed, kept.length), by_trial_95: byTrial([...perTrial.values()]), wrong: kept.filter((r) => r.wrong).length, off_by_a_quarter: kept.filter((r) => Math.abs(Math.exp(r.off) - 1) > 0.25).length };
  };
  const base = rates(labelled);
  const right = labelled.filter((r) => r.right);
  return { channels: base.channels, labels: base.labels, high: among((l) => l === "high"), high_or_medium: among((l) => l !== "low"), low: among((l) => l === "low"), right: right.length, right_not_high: right.filter((r) => r.label !== "high").length, right_low: right.filter((r) => r.label === "low").length };
}
const labelledGeo = (r, keep = () => true) => rows.filter(keep).map((x) => ({ trial: x.t.name, label: geoLabel(x.t, x.i, r), off: x.geo.off, missed: x.geo.missed, wrong: x.geo.wrong, right: x.geo.right }));
const labelledNational = (keep = () => true, volume = true) =>
  rows.filter(keep).map((x) => ({ trial: x.t.name, label: volume ? x.national.engine_label : rule.label("high", x.national.engine_flags), off: x.national.off, missed: x.national.missed, wrong: x.national.wrong, right: x.national.right }));

const combinations = [];
for (const volume of Object.keys(CANDIDATES.volume)) for (const national_only of Object.keys(CANDIDATES.national_only)) for (const few_geos of Object.keys(CANDIDATES.few_geos)) for (const inputs of Object.keys(CANDIDATES.inputs)) combinations.push({ rule: { volume, national_only, few_geos, inputs }, ...scored(labelledGeo({ volume, national_only, few_geos, inputs })) });

// Without any label: how the answers themselves do, geo against national, on the same rows.
const answers = (kept) => {
  const of = (which) => {
    const missed = kept.filter((r) => r[which].missed).length;
    return {
      missed,
      missed_share: share(missed, kept.length),
      wilson_95: wilson(missed, kept.length),
      wrong: kept.filter((r) => r[which].wrong).length,
      right: kept.filter((r) => r[which].right).length,
      median_log_error: kept.length ? round3(median(kept.map((r) => r[which].off))) : null,
      median_abs_log_error: kept.length ? round3(median(kept.map((r) => Math.abs(r[which].off)))) : null,
      median_interval_ratio: kept.length ? round3(median(kept.map((r) => r[which].interval_ratio))) : null,
      median_contraction: kept.length ? round3(median(kept.map((r) => r[which].contraction))) : null,
    };
  };
  return { channels: kept.length, geo: of("geo"), national: of("national") };
};
const GEOS = [...new Set(runs.map((t) => t.geos))].sort((a, b) => a - b);
const WEEKS = [...new Set(runs.map((t) => t.weeks))].sort((a, b) => a - b);
const KINDS = [...new Set(runs.map((t) => t.kind))];
const EFFECTS = [...new Set(runs.map((t) => t.effect))];
const CHANNELS = runs[0].channels;
const table = (keys, keep) => Object.fromEntries(keys.map((k) => [k, answers(rows.filter((r) => keep(r, k)))]));
const flagged = (name) => (r) => inputFlags(r.t, r.i, "national").includes(name);
const BINS = { none: [0, NO_LOCAL], under_half: [NO_LOCAL, LOCAL], half_or_more: [LOCAL, 1.01] };
const byLocal = (keep) => Object.fromEntries(Object.entries(BINS).map(([k, [lo, hi]]) => [k, answers(rows.filter((r) => keep(r) && r.local_share >= lo && r.local_share < hi))]));
// The rule every table by group is made with: the flags of the national model and nothing else.
const reference = { volume: "none", national_only: "none", few_geos: "none", inputs: "national" };
const resultFree = (r) => rule.label("high", r.geo.flags) !== "low";

const out = {
  measured,
  engine_commit,
  sampler,
  definitions: { ...DEFINITIONS, by_trial_95: "95% interval over trials resampled with replacement (1,000 times)" },
  candidates: CANDIDATES,
  trials: runs.length,
  channels: rows.length,
  answers: {
    all: answers(rows),
    by_geos: table(GEOS, (r, g) => r.t.geos === g),
    by_weeks: table(WEEKS, (r, w) => r.t.weeks === w),
    by_kind: table(KINDS, (r, k) => r.t.kind === k),
    by_effect: table(EFFECTS, (r, f) => r.t.effect === f),
    by_channel: table(CHANNELS, (r, c) => r.channel === c),
    by_channel_and_geos: Object.fromEntries(CHANNELS.map((c) => [c, table(GEOS, (r, g) => r.channel === c && r.t.geos === g)])),
    by_channel_and_kind: Object.fromEntries(CHANNELS.map((c) => [c, table(KINDS, (r, k) => r.channel === c && r.t.kind === k)])),
    // Channels whose national series raises the flag, by how much of their variation is local.
    seasonal_overlap_by_local_share: byLocal(flagged("seasonal_overlap")),
    low_variation_by_local_share: byLocal(flagged("low_variation")),
    collinear_by_local_share: byLocal(flagged("collinear")),
    no_input_flag_by_local_share: byLocal((r) => inputFlags(r.t, r.i, "national").length === 0),
    // The same with the channels the results already make low left out.
    seasonal_overlap_not_low_by_results: byLocal((r) => flagged("seasonal_overlap")(r) && resultFree(r)),
  },
  eta: Object.fromEntries(
    GEOS.map((g) => {
      const kept = rows.filter((r) => r.t.geos === g);
      const local = kept.filter((r) => r.local_share >= NO_LOCAL);
      const of = (list) => ({ channels: list.length, q05: round3(median(list.map((r) => r.geo.eta.q05))), q50: round3(median(list.map((r) => r.geo.eta.q50))), q95: round3(median(list.map((r) => r.geo.eta.q95))) });
      return [g, { with_local_variation: of(local), without: of(kept.filter((r) => r.local_share < NO_LOCAL)) }];
    }),
  ),
  points: Object.fromEntries(
    GEOS.flatMap((g) =>
      WEEKS.map((w) => {
        const kept = rows.filter((r) => r.t.geos === g && r.t.weeks === w);
        const range = (volume) => {
          const values = kept.map((r) => POINTS[volume](r.t, r.i));
          return [round3(Math.min(...values)), round3(Math.max(...values))];
        };
        return [`${g}_geos_${w}_weeks`, { national: range("national"), geo_points: range("geo_points"), effective: range("effective"), pooled: range("pooled"), pooled_knots: range("pooled_knots") }];
      }),
    ),
  ),
  convergence: {
    max_rhat_above_1_01: runs.filter((t) => t.geo.run.max_rhat > 1.01).length,
    min_ess_below_400: runs.filter((t) => t.geo.run.min_ess_bulk < 400).length,
    channels_not_converged: rows.filter((r) => r.geo.flags.includes("not_converged")).length,
    runs_with_divergences: runs.filter((t) => t.geo.run.divergent > 0).length,
    national_channels_not_converged: rows.filter((r) => r.national.flags.includes("not_converged")).length,
    national_runs_with_divergences: runs.filter((t) => t.national.run.divergent > 0).length,
  },
  // Among the channels the flags alone leave high or medium, those each volume rule makes low.
  lowered_by_volume: Object.fromEntries(
    Object.keys(CANDIDATES.volume).map((volume) => {
      const kept = rows.filter((r) => geoLabel(r.t, r.i, reference) !== "low" && geoLabel(r.t, r.i, { ...reference, volume }) === "low");
      const missed = kept.filter((r) => r.geo.missed).length;
      return [volume, { channels: kept.length, missed, share: share(missed, kept.length), wilson_95: wilson(missed, kept.length), right: kept.filter((r) => r.geo.right).length }];
    }),
  ),
  national_run: { with_volume_rule: scored(labelledNational()), without: scored(labelledNational(() => true, false)), without_by_geos: Object.fromEntries(GEOS.map((g) => [g, scored(labelledNational((r) => r.t.geos === g, false))])), without_by_kind: Object.fromEntries(KINDS.map((k) => [k, scored(labelledNational((r) => r.t.kind === k, false))])) },
  reference_rule: { rule: reference, by_geos: Object.fromEntries(GEOS.map((g) => [g, scored(labelledGeo(reference, (r) => r.t.geos === g))])), by_channel: Object.fromEntries(CHANNELS.map((c) => [c, scored(labelledGeo(reference, (r) => r.channel === c))])), by_weeks: Object.fromEntries(WEEKS.map((w) => [w, scored(labelledGeo(reference, (r) => r.t.weeks === w))])), by_kind: Object.fromEntries(KINDS.map((k) => [k, scored(labelledGeo(reference, (r) => r.t.kind === k))])) },
  combinations,
};
// The trials run again under the default sampler or a tighter prior on eta, beside their first runs.
const beside = (name) => {
  const other = kept(name);
  if (other === null) return null;
  const draws = other.sampler.chains * other.sampler.draws;
  const pairs = other.runs.flatMap((t) => {
    const first = runs.find((r) => r.name === t.name);
    const of = (run, n) => run.channels.map((c, i) => ({ ...judged(t.true.roi[i], c.roi), ratio: c.interval_ratio, eta: c.eta?.q50, off: Math.abs(Math.log(c.roi.q50 / t.true.roi[i])), label: rule.label("high", [...inputFlags(t, i, "national"), ...resultFlags(run.run, c, n)]) }));
    const zip = (which) => of(first[which], sampler.chains * sampler.draws).map((a, i) => ({ which, a, b: of(t[which], draws)[i] }));
    return [...zip("geo"), ...zip("national")];
  });
  const of = (which) => {
    const list = pairs.filter((p) => p.which === which);
    const side = (k) => ({ missed: list.filter((p) => p[k].missed).length, right: list.filter((p) => p[k].right).length, median_abs_log_error: round3(median(list.map((p) => p[k].off))), median_interval_ratio: round3(median(list.map((p) => p[k].ratio))), ...(which === "geo" ? { median_eta: round3(median(list.map((p) => p[k].eta))) } : {}) });
    return { channels: list.length, same_label: list.filter((p) => p.a.label === p.b.label).length, same_missed: list.filter((p) => p.a.missed === p.b.missed).length, first: side("a"), again: side("b") };
  };
  const runsOf = (list) => ({ max_rhat: round3(median(list.map((t) => t.geo.run.max_rhat))), min_ess_bulk: round3(median(list.map((t) => t.geo.run.min_ess_bulk))), with_divergences: list.filter((t) => t.geo.run.divergent > 0).length });
  return { sampler: other.sampler, trials: other.runs.length, geo: of("geo"), national: of("national"), convergence_medians: { first: runsOf(runs.filter((r) => other.runs.some((t) => t.name === r.name))), again: runsOf(other.runs) } };
};
if (!flag("--confirm")) {
  out.default_sampler = beside("geo_labels_default_sampler");
  out.eta_sd = { 0.5: beside("geo_labels_eta_0_5"), 0.1: beside("geo_labels_eta_0_1") };
}

const line = (s) => `h/m/l ${s.labels.high}/${s.labels.medium}/${s.labels.low} | high miss ${s.high.missed}/${s.high.n} ${s.high.share} ${s.high.by_trial_95} | h+m miss ${s.high_or_medium.missed}/${s.high_or_medium.n} ${s.high_or_medium.share} ${s.high_or_medium.by_trial_95} | wrong h ${s.high.wrong} hm ${s.high_or_medium.wrong} | low miss ${s.low.missed}/${s.low.n} | right ${s.right}, not high ${s.right_not_high}, low ${s.right_low}`;
for (const c of combinations) console.log(Object.values(c.rule).join(" / "), line(c));
console.log("national run", line(out.national_run.with_volume_rule));
console.log("national run, no volume rule", line(out.national_run.without));
writeResult(`${TRIALS}_rules`, out);
