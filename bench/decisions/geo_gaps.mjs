// Whether the labels of a geo model hold with periods without a record of the KPI: each trial as a
// national and as a geo model, with a record of every week and with the gaps of GAPS.
//   node bench/decisions/geo_gaps.mjs [--first-seed F] [--seeds N]
import { isMainThread } from "node:worker_threads";
import { option } from "../lib/args.mjs";
import { engineCommit, writeResult } from "../lib/results.mjs";
import { DEFINITIONS, SEED, answerJobs, judged, modelOf, rates, runAll, sample, trialData } from "../lib/trials.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

// Half the default warm-up and draws, as geo_labels.mjs.
const SAMPLER = { ...DEFAULT_SAMPLER, warmup: 500, draws: 1000 };
// Whether week `t` has a record. The block moves with the seed, from week 13 to 65 of the shortest.
const GAPS = {
  none: { is: "a record of every week", recorded: () => true },
  block: { is: "26 weeks in a row without a record", recorded: (t, seed) => t < 13 + 13 * (seed % 5) || t >= 39 + 13 * (seed % 5) },
  half: { is: "13 weeks with a record, 13 without, and so on", recorded: (t) => Math.floor(t / 13) % 2 === 0 },
};

function runTrial(e, trial) {
  const national = modelOf(e, { ...trial, kpi: trial.national_kpi, spend: trial.national_spend });
  const geo = modelOf(e, trial);
  geo.population = trial.population;
  const runs = {};
  for (const [gap, { recorded: at }] of Object.entries(GAPS)) {
    const recorded = trial.national_kpi.map((_, t) => at(t, trial.seed));
    for (const [name, model] of Object.entries({ national, geo })) {
      const gapped = { ...model, recorded };
      const { chains } = sample(e, gapped, SAMPLER);
      glue.build(e, gapped);
      const { channels } = glue.summarise(e, chains, [1], recorded.length, trial.channels.length);
      runs[`${name}_${gap}`] = channels.map((c, i) => ({ label: c.reliability.label, ...judged(trial.true.roi[i], c.roi) }));
    }
  }
  return runs;
}

if (!isMainThread) answerJobs(runTrial);
else {
  const first = option("--first-seed", 0);
  const seeds = option("--seeds", 1);
  const commit = engineCommit();
  const trials = trialData("geo", "--first", first, "--count", seeds);
  const runs = await runAll(new URL(import.meta.url), trials, (progress, run) => console.log(progress, JSON.stringify(run)), {});
  const missed = (rows, labels) => {
    const of = rows.filter((c) => labels.includes(c.label));
    return `${of.filter((c) => c.missed).length} of ${of.length}`;
  };
  const found = Object.keys(runs[0]).map((run) => {
    const rows = runs.flatMap((r) => r[run]);
    return [run, { ...rates(rows), missed_among_high: missed(rows, ["high"]), missed_among_high_or_medium: missed(rows, ["high", "medium"]) }];
  });
  writeResult("geo_gaps", {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: commit,
    sampler: { ...SAMPLER, seed: SEED },
    trials: trials.length,
    seeds: [first, first + seeds - 1],
    gaps: Object.fromEntries(Object.entries(GAPS).map(([name, { is }]) => [name, is])),
    definitions: DEFINITIONS,
    bar: "with gaps, the channels of the geo model labelled high or medium miss the truth no more often than those of the national model",
    runs: Object.fromEntries(found),
  });
}
