// How often the labels are wrong, on every weekly trial run as the application runs it.
//   node bench/decisions/labels.mjs [--seeds N] [--first-seed F]
import { isMainThread } from "node:worker_threads";
import { option } from "../lib/args.mjs";
import { writeResult } from "../lib/results.mjs";
import { sum } from "../lib/stats.mjs";
import { DEFINITIONS, SEED, answerJobs, fullRun, judged, modelOf, rates, readTrials, runAll } from "../lib/trials.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

function runTrial(e, trial) {
  const results = fullRun(e, modelOf(e, trial));
  return {
    name: trial.name,
    kind: trial.kind,
    effect: trial.effect,
    periods: trial.kpi.length,
    run: { data_level: results.run.data_level, flags: results.run.flags, divergent: results.run.divergent },
    baseline_share: { true: 1 - sum(trial.true.share), estimated: results.baseline.reduce((a, s) => a + s.mean, 0) / sum(trial.kpi) },
    channels: results.channels.map((c, i) => {
      const { q05, q50, q95 } = c.roi;
      return {
        name: trial.channels[i],
        true_roi: trial.true.roi[i],
        roi: { q05, q50, q95 },
        label: c.reliability.label,
        flags: c.reliability.flags,
        ...judged(trial.true.roi[i], c.roi),
      };
    }),
  };
}

if (!isMainThread) answerJobs(runTrial);
else {
  const firstSeed = option("--first-seed", 0);
  const { seeds: seedRange, trials } = readTrials(firstSeed, option("--seeds", null));
  const done = await runAll(new URL(import.meta.url), trials, (progress, result) => {
    const labels = result.channels.map((c) => `${c.label}${c.wrong ? "(wrong)" : ""}`).join(" ");
    console.log(`${progress} ${result.name}: ${labels}`);
  });

  const channelsOf = (keep) => done.filter(keep).flatMap((t) => t.channels);
  const kinds = [...new Set(done.map((t) => t.kind))];
  const effects = [...new Set(done.map((t) => t.effect))];
  const byType = Object.fromEntries(
    kinds.map((kind) => [kind, Object.fromEntries(effects.map((effect) => [effect, rates(channelsOf((t) => t.kind === kind && t.effect === effect))]))]),
  );
  const all = rates(channelsOf(() => true));
  console.log(JSON.stringify(all));
  for (const [kind, row] of Object.entries(byType)) {
    for (const [effect, r] of Object.entries(row)) {
      console.log(`${kind} ${effect}: high ${r.labels.high} medium ${r.labels.medium} low ${r.labels.low} | wrong ${r.wrong}/${r.channels} | wrong among high ${r.wrong_among_high} | among high+medium ${r.wrong_among_high_or_medium} | right not high ${r.right_not_high}`);
    }
  }
  writeResult(firstSeed === 0 ? "labels" : `labels-seeds-${seedRange[0]}-${seedRange[1]}`, {
    sampler: { ...DEFAULT_SAMPLER, seed: SEED },
    trial_seeds: seedRange,
    definitions: DEFINITIONS,
    trials: done.length,
    all,
    by_effect: Object.fromEntries(effects.map((effect) => [effect, rates(channelsOf((t) => t.effect === effect))])),
    by_type: byType,
    runs: done,
  });
}
