// What the measurements on the synthetic trials share: the trials, a trial's model as the
// application builds it, a run under the default sampler, the threads they run on, and what a run
// got right for a channel.
import { readFileSync } from "node:fs";
import { availableParallelism } from "node:os";
import { Worker, parentPort, workerData } from "node:worker_threads";
import { pythonJson } from "./python.mjs";
import { buildPackage } from "./repo.mjs";
import { share, sum } from "./stats.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { instantiate } from "../../engine_worker/js/host.mjs";
import { groupModel, mediaModel } from "../../npm/src/layers.ts";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

export const SEED = 1;
// Wrong: missed, or the median more than FAR from the true ROI, relatively. Right: not missed,
// and the median within CLOSE of the truth.
const FAR = 0.5;
const CLOSE = 0.25;

// The lower of two labels, by their rank.
const RANK = { low: 0, medium: 1, high: 2 };
export const lower = (a, b) => (RANK[a] <= RANK[b] ? a : b);

export const DEFINITIONS = {
  missed: "the true ROI is outside the 90% interval",
  wrong: `missed, or the median more than ${FAR * 100}% from the true ROI`,
  right: `not missed, and the median within ${CLOSE * 100}% of the true ROI`,
  wrong_among_high: "of the channels labelled high, the share that is wrong",
  wrong_among_high_or_medium: "of the channels labelled high or medium, the share that is wrong",
  right_not_high: "of the channels that are right, the share not labelled high",
};

// The output of a command of bench/decisions/trial_data.py.
export const trialData = (...args) => pythonJson("decisions/trial_data.py", args);

// The weekly trials (trials.trial of bench/reference) of seeds `first` to `first + count - 1` (count defaults to
// TRIAL_SEEDS), with the range of seeds they cover.
export const readTrials = (first, count = null) => trialData("weekly", "--first", first, ...(count === null ? [] : ["--count", count]));

// The trials with two media per group (trials.layered_trial), every seed.
export const readLayeredTrials = () => trialData("layered");

// A trial's model as the application builds it: the default priors, or for a count KPI the prior
// of the paid channels from the KPI and spend totals; `config` null for the default baseline.
export function modelOf(e, trial, config = null) {
  let priors;
  if (trial.count) {
    const paid = glue.paidTotalPrior(e, sum(trial.kpi), trial.spend.map(sum));
    priors = { ...glue.defaultPriors(e, "media"), ...paid };
  }
  const model = {
    kpi: trial.kpi,
    controls: [],
    channels: trial.spend.map((spend) => ({ variable: "media", effect: "roi", spend, media: spend, frequency: null, priors })),
    periodsPerYear: trial.periods_per_year,
  };
  return config === null ? model : { ...model, config };
}

// The models of an analysis in layers of a trial with named media: that of the media and that of
// the groups, whose prior of a count KPI is made again for the groups' spend.
export function layeredModels(e, trial, config = null) {
  const grouping = { groupOf: trial.group_of, names: trial.groups };
  const base = modelOf(e, trial, config);
  base.channels.forEach((c, i) => (c.name = trial.media[i]));
  const summed = groupModel(base, grouping).channels;
  const groups = modelOf(e, { ...trial, spend: summed.map((c) => c.spend) }, config);
  groups.channels.forEach((c, g) => (c.name = summed[g].name));
  return { grouping, media: mediaModel(base, grouping), groups };
}

// The options of chain `c` under `sampler` (its chains, warm-up and draws), the default target
// acceptance and seed SEED.
export const chainOptions = (sampler, c) => ({ seed: SEED, chain: c, warmup: sampler.warmup, draws: sampler.draws, targetAccept: DEFAULT_SAMPLER.targetAccept });

// The chains of `model` under `sampler`, with the number of parameters of a draw.
export function sample(e, model, sampler = DEFAULT_SAMPLER) {
  const params = glue.build(e, model);
  const chains = Array.from({ length: sampler.chains }, (_, c) => glue.chain(e, chainOptions(sampler, c)));
  return { params, chains };
}

// A fresh model with every chain pooled: what the worker does before a summary or a plan.
export function pool(e, model, chains) {
  glue.build(e, model);
  glue.pool(e, chains);
}

// The summary of `chains` of `model`, as the package's worker makes it.
export function summarised(e, model, chains) {
  glue.build(e, model);
  return glue.summarise(e, chains, [...DEFAULT_MULTIPLIERS], model.kpi.length, model.channels.length);
}

// The full run of `model` under the default sampler, summarised.
export const fullRun = (e, model) => summarised(e, model, sample(e, model).chains);

// The full run of a model of named, grouped channels: the summary, with names, and its layers.
export function fullRunWithLayers(e, model) {
  const results = fullRun(e, model);
  results.channels.forEach((c, i) => (c.name = model.channels[i].name));
  results.layers = glue.layers(e, model.channels.map((c) => c.group ?? -1), model.channels.length);
  return results;
}

// What a run got right for a channel whose true ROI is `truth`.
export function judged(truth, { q05, q50, q95 }) {
  const missed = truth < q05 || truth > q95;
  const off = Math.abs(q50 / truth - 1);
  return { missed, wrong: missed || off > FAR, right: !missed && off <= CLOSE };
}

// Builds npm/ and runs every job through `script` (the caller, whose worker side calls
// answerJobs), one job at a time per thread; results in the order of the jobs. The worker side
// reads `options` as `workerData.options`; `options.wasm` is another engine to run them on.
export function runAll(script, jobs, report, options = null) {
  const wasm = options?.wasm ?? buildPackage();
  const done = new Array(jobs.length);
  let next = 0;
  let finished = 0;
  return new Promise((resolve, reject) => {
    const threads = Math.min(availableParallelism(), jobs.length);
    for (let w = 0; w < threads; w++) {
      const worker = new Worker(script, { workerData: { wasm, options } });
      const give = () => {
        if (next >= jobs.length) return void worker.terminate();
        const index = next++;
        worker.once("message", (result) => {
          done[index] = result;
          finished++;
          report(`${finished}/${jobs.length}`, result);
          if (finished === jobs.length) resolve(done);
          give();
        });
        worker.postMessage(jobs[index]);
      };
      worker.on("error", reject);
      give();
    }
  });
}

// The worker side of runAll: answers each job with `run(e, job)`.
export async function answerJobs(run) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (job) => parentPort.postMessage(run(e, job)));
}

// The rates of a group of channel results, each with its `label`, `missed`, `wrong` and `right`.
export function rates(rows) {
  const count = (keep) => rows.filter(keep).length;
  const high = count((c) => c.label === "high");
  const highOrMedium = count((c) => c.label !== "low");
  const right = count((c) => c.right);
  return {
    channels: rows.length,
    labels: { high, medium: highOrMedium - high, low: rows.length - highOrMedium },
    missed: count((c) => c.missed),
    wrong: count((c) => c.wrong),
    right,
    wrong_among_high: share(count((c) => c.label === "high" && c.wrong), high),
    wrong_among_high_or_medium: share(count((c) => c.label !== "low" && c.wrong), highOrMedium),
    right_not_high: share(count((c) => c.right && c.label !== "high"), right),
  };
}

// A channel's label from its run's data level and its flags, as the reference makes it
// (MODEL.md "Reliability labels"), with the reference's ratio below which the data level is low
// and its thresholds of the flags.
export function labelRule() {
  const { low_flags: lowFlags, ratio_low: ratioLow, thresholds } = trialData("label-rule");
  const label = (level, flags) => (level === "low" || flags.some((f) => lowFlags.includes(f)) ? "low" : flags.length > 0 ? "medium" : "high");
  return { label, ratioLow, thresholds };
}
