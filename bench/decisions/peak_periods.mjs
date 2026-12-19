// What entering the recurring peaks of the KPI as a period does to the labels, on the weekly trials.
//   node bench/decisions/peak_periods.mjs [--seeds N] [--first-seed F]
import { isMainThread } from "node:worker_threads";
import { option } from "../lib/args.mjs";
import { writeResult } from "../lib/results.mjs";
import { DEFINITIONS, SEED, answerJobs, fullRun, judged, labelRule, modelOf, rates, runAll, trialData } from "../lib/trials.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const CONTROLS = ["none", "truth", "found"];
const RULES = ["R0", "R1", "R2"];

function runTrial(e, trial) {
  const controls = {};
  for (const v of CONTROLS) {
    const series = trial.controls[v];
    if (v !== "none" && series === null) continue;
    const model = modelOf(e, trial);
    const results = fullRun(e, series === null ? model : { ...model, controls: [series] });
    controls[v] = {
      data_level: results.run.data_level,
      channels: results.channels.map((c, i) => ({
        label: c.reliability.label,
        flags: c.reliability.flags,
        roi: { q05: c.roi.q05, q50: c.roi.q50, q95: c.roi.q95 },
        ...judged(trial.true.roi[i], c.roi),
      })),
    };
  }
  return { name: trial.name, kind: trial.kind, effect: trial.effect, true_roi: trial.true.roi, found: trial.found, overlap: trial.overlap, controls };
}

if (!isMainThread) answerJobs(runTrial);
else {
  const count = option("--seeds", null);
  const { seeds, trials } = trialData("peaks", "--first", option("--first-seed", 0), ...(count === null ? [] : ["--count", count]));
  const done = await runAll(new URL(import.meta.url), trials, (progress, r) => console.log(`${progress} ${r.name}`));

  const { label: labelOf } = labelRule();
  // A channel's result with seasonal_overlap as `rule` judges it.
  const underRule = (t, v, rule, c, i) => {
    const flags = c.flags.filter((f) => f !== "seasonal_overlap").concat(t.overlap[v][rule][i] ? ["seasonal_overlap"] : []);
    return { ...c, flags, label: labelOf(t.controls[v].data_level, flags), kind: t.kind };
  };
  const rows = (v, rule, keep = () => true) =>
    done.filter((t) => t.controls[v] !== undefined && keep(t)).flatMap((t) => t.controls[v].channels.map((c, i) => underRule(t, v, rule, c, i)));
  const byType = (list) => Object.fromEntries([...new Set(list.map((c) => c.kind))].map((kind) => [kind, rates(list.filter((c) => c.kind === kind))]));
  // The comparison over the trials every control ran on: the types whose KPI has peaks and in which some were found.
  const everyControl = (t) => CONTROLS.every((v) => t.controls[v] !== undefined);
  const results = [];
  for (const v of CONTROLS) {
    for (const rule of RULES) {
      const all = rows(v, rule);
      const common = rows(v, rule, everyControl);
      results.push({ control: v, rule, all: { ...rates(all), by_type: byType(all) }, trials_with_every_control: rates(common) });
    }
  }
  // Under R0 the labels rebuilt from the flags are the engine's: the rule above is the engine's.
  const verify = CONTROLS.every((v) => done.every((t) => t.controls[v] === undefined || t.controls[v].channels.every((c, i) => underRule(t, v, "R0", c, i).label === c.label)));
  const out = {
    sampler: { ...DEFAULT_SAMPLER, seed: SEED },
    trial_seeds: seeds,
    controls: {
      none: "no control",
      truth: "the true periods of the KPI's peaks (synthetic.trial_peaks), for the types whose KPI has them",
      found: "the periods of the bins recurring_peaks finds in the KPI, when it finds any",
    },
    rules: {
      R0: "seasonal_overlap as MODEL.md has it: the calendar shares of the raw variable and KPI",
      R1: "the calendar shares of what remains after a constant and the control",
      R2: "the calendar shares of what remains after the default baseline (knots and Fourier terms) and the control",
    },
    definitions: {
      ...DEFINITIONS,
      covered: "periods of the true peaks inside the periods found",
      others: "periods found outside the true peaks",
      trials_with_every_control: "the rates over the trials that ran under all three controls",
    },
    labels_reproduced: verify,
    found: done.map((t) => ({ name: t.name, ...t.found })),
    results,
    runs: done,
  };
  for (const r of results) {
    const a = r.all;
    const c = r.trials_with_every_control;
    console.log(`${r.control.padEnd(6)} ${r.rule} | all: high ${a.labels.high} wrong among high ${a.wrong_among_high} wrong ${a.wrong} right ${a.right} | shared: high ${c.labels.high} wrong among high ${c.wrong_among_high} wrong ${c.wrong} right ${c.right}`);
  }
  console.log(`labels reproduced from flags: ${verify}`);
  writeResult("peak_periods", out);
}
