// The candidate rules of the labels of the results per geo, on two sets of the runs of geo_effects.mjs.
// The bar, set before the second set was run through: a geo's high or medium misses the truth no more
// often than the country's, each channel counting once however many geos it has (`missed_by_channel`).
//   node bench/decisions/geo_effects_report.mjs
import { readResult, writeResult } from "../lib/results.mjs";
import { round3, share, sum } from "../lib/stats.mjs";
import { DEFINITIONS, judged, labelRule, lower, rates } from "../lib/trials.mjs";

const SEEDS = { chosen_on: "0-1", confirmed_on: "2-3" };
const { interval_low: LOW, interval_medium: MEDIUM } = labelRule().thresholds;
const capped = (label, low, medium) => lower(label, low ? "low" : medium ? "medium" : "high");
const width = (r) => r.roi[2] / r.roi[0];
// `z_sd`: how much of its Normal(0, 1) prior a geo's deviation keeps, 1 when the data say nothing.
const RULES = {
  channel: ["the channel's label", (r) => r.label],
  interval: ["at most what the geo's own interval allows", (r) => capped(r.label, width(r) > LOW, width(r) > MEDIUM)],
  ...Object.fromEntries(
    [0.95, 0.9, 0.85, 0.8, 0.7].map((most) => [
      `interval_z_${most}`,
      [`interval, and low when the sd of z is above ${most}`, (r) => capped(r.label, width(r) > LOW || r.z_sd > most, width(r) > MEDIUM)],
    ]),
  ),
  ...Object.fromEntries(
    [0.9, 0.8, 0.7].map((most) => [
      `interval_z_medium_${most}`,
      [`interval, and at most medium when the sd of z is above ${most}`, (r) => capped(r.label, width(r) > LOW, width(r) > MEDIUM || r.z_sd > most)],
    ]),
  ),
  interval_medium: ["interval, and never above medium", (r) => capped(r.label, width(r) > LOW, true)],
};

const rowsOf = (runs) =>
  runs.flatMap((t) =>
    t.channels.flatMap((c) => c.geos.map((g) => ({ ...g, channel: `${t.name} ${c.name}`, label: c.label, national: c.true, ...judged(g.true, { q05: g.roi[0], q50: g.roi[1], q95: g.roi[2] }) }))),
  );
const missed = (rows) => ({ of: rows.length, missed: rows.filter((r) => r.missed).length, share: share(rows.filter((r) => r.missed).length, rows.length) });
// The mean over the channels of the share of their geos that missed.
function missedByChannel(rows) {
  const of = Map.groupBy(rows, (r) => r.channel);
  const shares = [...of.values()].map((geos) => geos.filter((r) => r.missed).length / geos.length);
  return { channels: of.size, share: of.size === 0 ? null : round3(sum(shares) / of.size) };
}
const byLabel = (rows) => ({ ...rates(rows), missed_by_channel: missedByChannel(rows.filter((r) => r.label !== "low")), missed_high: missed(rows.filter((r) => r.label === "high")), missed_high_or_medium: missed(rows.filter((r) => r.label !== "low")) });

// How often a geo said to be above the country (or below, at the other end) is, and how often its true
// ROI is over a tenth away from the country's on the other side than said.
const BANDS = [0, 0.05, 0.1, 0.25, 0.5, 0.75, 0.9, 0.95, 1.0001];
const above = (rows) =>
  BANDS.slice(1).map((to, k) => {
    const band = rows.filter((r) => r.above >= BANDS[k] && r.above < to);
    return {
      from: BANDS[k], to: Math.min(to, 1), geos: band.length, truly_above: share(band.filter((r) => r.true > r.national).length, band.length),
      wrong_way: share(band.filter((r) => (BANDS[k] < 0.5 ? r.true > 1.1 * r.national : r.true < r.national / 1.1)).length, band.length),
    };
  });

const found = Object.fromEntries(
  Object.entries(SEEDS).map(([use, seeds]) => {
    const { runs } = readResult(`geo_effects-seeds-${seeds}`);
    const rows = rowsOf(runs);
    const channels = runs.flatMap((t) => t.channels.map((c) => ({ channel: `${t.name} ${c.name}`, label: c.label, ...judged(c.true, { q05: c.roi[0], q50: c.roi[1], q95: c.roi[2] }) })));
    const labelled = (rule) => rows.map((r) => ({ ...r, label: rule(r) }));
    return [
      use,
      {
        seeds,
        trials: runs.length,
        country: byLabel(channels),
        all_geos: missed(rows),
        rules: Object.fromEntries(Object.entries(RULES).map(([name, [, rule]]) => [name, byLabel(labelled(rule))])),
        above: { all: above(rows), high_or_medium: above(labelled(RULES.interval[1]).filter((r) => r.label !== "low")) },
      },
    ];
  }),
);
writeResult("geo_effects", { definitions: DEFINITIONS, rules: Object.fromEntries(Object.entries(RULES).map(([name, [is]]) => [name, is])), ...found });
