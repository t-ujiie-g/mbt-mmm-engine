// What the scripts on the trials of bench/reference/synthetic.py share (Phase 9): the trials, a
// trial's model as the application builds it, a run under the default sampler, the threads they
// run on, and what a run got right for a channel.
import { execFileSync } from "node:child_process";
import { availableParallelism } from "node:os";
import { join } from "node:path";
import { Worker } from "node:worker_threads";
import { root } from "./harness.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

export const SEED = 1;
// What a run got right for a channel. Missed: the true ROI is outside the 90% interval. Far: the
// median is more than FAR from the true ROI, relatively. Wrong: missed or far. Right: inside the
// interval and the median within CLOSE of the truth.
export const FAR = 0.5;
export const CLOSE = 0.25;

export const DEFINITIONS = {
  missed: "the true ROI is outside the 90% interval",
  wrong: `missed, or the median more than ${FAR * 100}% from the true ROI`,
  right: `not missed, and the median within ${CLOSE * 100}% of the true ROI`,
  wrong_among_high: "of the channels labelled high, the share that is wrong",
  wrong_among_high_or_medium: "of the channels labelled high or medium, the share that is wrong",
  right_not_high: "of the channels that are right, the share not labelled high",
};

// The trials of seeds `first` to `first + count - 1` (count defaults to TRIAL_SEEDS), with the
// range of seeds they cover. synthetic.trial spaces the generator seeds of the effects 100 apart.
export function readTrials(first, count) {
  if (!(first >= 0 && first + (count ?? 5) <= 100)) throw new RangeError("trials: seeds run from 0 to 99");
  const script = [
    "import json, synthetic",
    `seeds = range(${first}, ${first} + ${count ?? "synthetic.TRIAL_SEEDS"})`,
    "out = [synthetic.trial(k, f, s) for k in synthetic.TRIAL_KINDS for f in synthetic.TRIAL_EFFECTS for s in seeds]",
    "for d in out: d['spend'] = d['spend'].T.tolist(); d['kpi'] = d['kpi'].tolist(); d.pop('contribution')",
    "print(json.dumps({'seeds': [seeds.start, seeds.stop - 1], 'trials': out}))",
  ].join("\n");
  return python(script);
}

// The trials with two media per group (synthetic.layered_trial), every seed: spend per
// medium, one array per medium.
export function readLayeredTrials() {
  const script = [
    "import json, synthetic",
    "out = synthetic.layered_trials()",
    "for d in out: d['spend'] = d['spend'].T.tolist(); d['kpi'] = d['kpi'].tolist()",
    "print(json.dumps(out))",
  ].join("\n");
  return python(script);
}

function python(script) {
  return JSON.parse(execFileSync("python3", ["-c", script], { cwd: join(root, "bench/reference"), encoding: "utf8", maxBuffer: 1 << 28 }));
}

// A trial's model as the application builds it: the default priors, or for a count KPI the prior
// of the paid channels from the KPI and spend totals; `config` null for the default baseline.
export function modelOf(e, trial, config = null) {
  let priors;
  if (trial.count) {
    const paid = glue.paidTotalPrior(e, trial.kpi.reduce((a, b) => a + b, 0), trial.spend.map((s) => s.reduce((a, b) => a + b, 0)));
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

// The full run of `model` under the default sampler (seed SEED), summarised.
export function fullRun(e, model) {
  glue.build(e, model);
  const chains = [];
  for (let c = 0; c < DEFAULT_SAMPLER.chains; c++) {
    chains.push(glue.chain(e, { seed: SEED, chain: c, warmup: DEFAULT_SAMPLER.warmup, draws: DEFAULT_SAMPLER.draws, targetAccept: DEFAULT_SAMPLER.targetAccept }));
  }
  glue.build(e, model);
  return glue.summarise(e, chains, [...DEFAULT_MULTIPLIERS], model.kpi.length, model.channels.length);
}

// What a run got right for a channel whose true ROI is `truth`.
export function judged(truth, { q05, q50, q95 }) {
  const missed = truth < q05 || truth > q95;
  const off = Math.abs(q50 / truth - 1);
  return { missed, wrong: missed || off > FAR, right: !missed && off <= CLOSE };
}

// Runs every trial through `script` (this module's caller, as a worker that answers each trial
// with its result), one trial at a time per thread; results in the order of the trials.
export function runAll(script, trials, workerData, report) {
  const done = new Array(trials.length);
  let next = 0;
  let finished = 0;
  return new Promise((resolve, reject) => {
    const threads = Math.min(availableParallelism(), trials.length);
    for (let w = 0; w < threads; w++) {
      const worker = new Worker(script, { workerData });
      const give = () => {
        if (next >= trials.length) return void worker.terminate();
        const index = next++;
        worker.once("message", (result) => {
          done[index] = result;
          finished++;
          report(`${finished}/${trials.length}`, result);
          if (finished === trials.length) resolve(done);
          give();
        });
        worker.postMessage(trials[index]);
      };
      worker.on("error", reject);
      give();
    }
  });
}

// The rates of a group of channel results, each with its `label`, `missed`, `wrong` and `right`.
export function rates(rows) {
  const count = (keep) => rows.filter(keep).length;
  const share = (part, whole) => (whole === 0 ? null : Math.round((1000 * part) / whole) / 1000);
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

// The commit the engine was built from, marked when the working tree differs outside bench/results.
export function engineCommit() {
  const git = (...args) => execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim();
  return git("rev-parse", "--short", "HEAD") + (git("status", "--porcelain", "--", ".", ":!bench/results") ? " with uncommitted changes" : "");
}
