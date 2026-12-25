// The flags of the runs geo_labels.mjs keeps, made from their draws and inputs.
import { sum } from "./stats.mjs";

// `seasonal_overlap` as the engine of those runs had it, up to 0.1.0: both calendar shares from here on.
export const SEASON_OVERLAP = 0.4;

// The number of geos that count when they are weighed by population.
export const effectiveGeos = (population) => sum(population) ** 2 / sum(population.map((p) => p * p));

// The flags of the inputs of channel `i` of the trial `t` under the thresholds `T`, read as
// `reading` says (CANDIDATES.inputs of geo_labels_report.mjs).
export function inputFlags(T, t, i, reading) {
  const c = t.inputs.channels[i];
  const geo = reading === "per_geo";
  if (reading === "local" && c.local_share >= T.local_variation_share) return [];
  const flags = [];
  if ((geo ? c.geo_active_periods : c.active_periods) < T.min_active_periods) flags.push("few_active_periods");
  const varies = reading === "local_variation" && c.local_share >= T.local_variation_share;
  if ((geo ? c.geo_variation : c.variation) < T.min_variation && !varies) flags.push("low_variation");
  if ((geo ? c.geo_max_correlation : c.max_correlation) > T.max_correlation) flags.push("collinear");
  const kpi = geo ? t.inputs.geo_kpi_calendar_share : t.inputs.kpi_calendar_share;
  if ((geo ? c.geo_calendar_share : c.calendar_share) >= SEASON_OVERLAP && kpi >= SEASON_OVERLAP) flags.push("seasonal_overlap");
  return flags;
}

// The flags of the results `c` of a channel of `run`, over `draws` draws.
export function resultFlags(T, run, c, draws) {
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
