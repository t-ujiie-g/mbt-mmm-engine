// Whether the labels of a geo model hold with periods without a record of the KPI: each trial as a
// national and as a geo model with one of GAPS, which change place from one seed to the next.
//   node bench/decisions/geo_gaps.mjs [--first-seed F] [--seeds N]   (N even: each gap on every design)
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
  block: { is: "26 weeks in a row without a record", recorded: (t, seed) => t < 13 + 13 * (seed % 5) || t >= 39 + 13 * (seed % 5) },
  half: { is: "13 weeks with a record, 13 without, and so on", recorded: (t) => Math.floor(t / 13) % 2 === 0 },
};

function runTrial(e, trial) {
  const national = modelOf(e, { ...trial, kpi: trial.national_kpi, spend: trial.national_spend });
  const geo = modelOf(e, trial);
  geo.population = trial.population;
  const recorded = trial.national_kpi.map((_, t) => GAPS[trial.gap].recorded(t, trial.seed));
  const labelled = (model) => {
    const { chains } = sample(e, { ...model, recorded }, SAMPLER);
    glue.build(e, { ...model, recorded });
    const { channels } = glue.summarise(e, chains, [1], recorded.length, trial.channels.length);
    return channels.map((c, i) => ({ label: c.reliability.label, ...judged(trial.true.roi[i], c.roi) }));
  };
  return { gap: trial.gap, national: labelled(national), geo: labelled(geo) };
}

if (!isMainThread) answerJobs(runTrial);
else {
  const first = option("--first-seed", 0);
  const seeds = option("--seeds", 2);
  const commit = engineCommit();
  const trials = trialData("geo", "--first", first, "--count", seeds);
  const kinds = Object.keys(GAPS);
  trials.forEach((t, i) => (t.gap = kinds[(i + Math.floor(i / 4) + t.seed) % kinds.length]));
  const runs = await runAll(new URL(import.meta.url), trials, (progress, run) => console.log(progress, JSON.stringify(run)), {});
  const missed = (rows, labels) => {
    const of = rows.filter((c) => labels.includes(c.label));
    return `${of.filter((c) => c.missed).length} of ${of.length}`;
  };
  const found = (model, gaps) => {
    const rows = runs.filter((r) => gaps.includes(r.gap)).flatMap((r) => r[model]);
    return { ...rates(rows), missed_among_high: missed(rows, ["high"]), missed_among_high_or_medium: missed(rows, ["high", "medium"]) };
  };
  const both = (gaps) => ({ national: found("national", gaps), geo: found("geo", gaps) });
  writeResult(first === 0 ? "geo_gaps" : `geo_gaps-seeds-${first}-${first + seeds - 1}`, {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: commit,
    sampler: { ...SAMPLER, seed: SEED },
    trials: trials.length,
    seeds: [first, first + seeds - 1],
    gaps: Object.fromEntries(Object.entries(GAPS).map(([name, { is }]) => [name, is])),
    definitions: DEFINITIONS,
    bar: "with gaps, the channels of the geo model labelled high or medium miss the truth no more often than those of the national model",
    runs: { all: both(kinds), ...Object.fromEntries(kinds.map((gap) => [gap, both([gap])])) },
  });
}
