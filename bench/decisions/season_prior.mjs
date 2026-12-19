// Whether a seasonal prior that shrinks with order does better than the default baseline, on the
// weekly trials under ten settings.
//   node bench/decisions/season_prior.mjs [--seeds N] [--first-seed F]
import { isMainThread } from "node:worker_threads";
import { option } from "../lib/args.mjs";
import { fixtureConfig } from "../lib/harness.mjs";
import { writeResult } from "../lib/results.mjs";
import { medianAndQ90 } from "../lib/stats.mjs";
import { DEFINITIONS, SEED, answerJobs, fullRun, judged, modelOf, rates, readTrials, runAll } from "../lib/trials.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const RAISED_ORDER = 8;
// (season_sd, season_power) candidates.
const PRIORS = [
  [1, 1],
  [0.5, 1],
  [1, 2],
  [0.5, 2],
];
const prior = ([sd, power]) => `s${sd}_p${power}`;
const SETTINGS = ["default", `order${RAISED_ORDER}`, ...PRIORS.map((p) => `order${RAISED_ORDER}_${prior(p)}`), ...PRIORS.map(prior)];

// The baselines tried on `T` periods of which a year has `perYear`, against the one the datasets
// carry (`default`).
function baselines(T, perYear) {
  const d = fixtureConfig(T, perYear);
  const raised = { ...d, fourier_order: d.fourier_order === 0 ? 0 : Math.min(RAISED_ORDER, Math.floor(Math.floor(perYear) / 2)) };
  const out = { default: d, [`order${RAISED_ORDER}`]: raised };
  for (const p of PRIORS) {
    const [season_sd, season_power] = p;
    out[`order${RAISED_ORDER}_${prior(p)}`] = { ...raised, season_sd, season_power };
    out[prior(p)] = { ...d, season_sd, season_power };
  }
  return out;
}

function runTrial(e, trial) {
  const settings = {};
  for (const [key, config] of Object.entries(baselines(trial.kpi.length, trial.periods_per_year))) {
    const results = fullRun(e, modelOf(e, trial, config));
    settings[key] = {
      config,
      roi: results.channels.map((c) => ({ q05: c.roi.q05, q50: c.roi.q50, q95: c.roi.q95 })),
      labels: results.channels.map((c) => c.reliability.label),
    };
  }
  return { name: trial.name, kind: trial.kind, effect: trial.effect, true_roi: trial.true.roi, settings };
}

if (!isMainThread) answerJobs(runTrial);
else {
  const { seeds: seedRange, trials } = readTrials(option("--first-seed", 0), option("--seeds", null));
  const done = await runAll(new URL(import.meta.url), trials, (progress, r) => console.log(`${progress} ${r.name}`));

  const rowsOf = (setting) =>
    done.flatMap((t) =>
      t.true_roi.map((truth, i) => {
        const roi = t.settings[setting].roi[i];
        return { kind: t.kind, label: t.settings[setting].labels[i], ...judged(truth, roi), error: Math.abs(Math.log(roi.q50 / truth)), width: roi.q95 / roi.q05 };
      }),
    );
  const summary = (rows) => ({ ...rates(rows), log_error: medianAndQ90(rows.map((r) => r.error)), interval_ratio: medianAndQ90(rows.map((r) => r.width)) });
  const kinds = [...new Set(done.map((t) => t.kind))];
  const bySetting = Object.fromEntries(
    SETTINGS.map((s) => {
      const rows = rowsOf(s);
      return [s, { ...summary(rows), by_type: Object.fromEntries(kinds.map((k) => [k, summary(rows.filter((r) => r.kind === k))])) }];
    }),
  );
  const out = {
    sampler: { ...DEFAULT_SAMPLER, seed: SEED },
    trial_seeds: seedRange,
    settings: SETTINGS,
    definitions: {
      ...DEFINITIONS,
      log_error: "|log(median ROI / true ROI)| over the channels: median and 90% point",
      interval_ratio: "q95 / q05 of the ROI over the channels: median and 90% point",
    },
    by_setting: bySetting,
    runs: done,
  };
  for (const [s, r] of Object.entries(bySetting)) {
    console.log(
      `${s.padEnd(18)} high ${r.labels.high} medium ${r.labels.medium} | wrong among high ${r.wrong_among_high} | among high+medium ${r.wrong_among_high_or_medium} | right not high ${r.right_not_high} | right ${r.right} wrong ${r.wrong} | log error ${r.log_error.median} | interval ${r.interval_ratio.median}`,
    );
  }
  writeResult("season_prior", out);
}
