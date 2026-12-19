// What entering the recurring peaks of the KPI as a period does (Phase 9, step 4): every trial of
// bench/reference/synthetic.py run as bench/labels.mjs runs it, without a control ("none"), with
// the true periods of the peaks as one ("truth", for the types whose KPI has them), and with the
// periods the reference's recurring_peaks finds ("found", when it finds any). Per trial: what was
// found against the true peaks, and per channel its label and ROI under each. Then the rates of
// bench/labels.mjs per control, and what they would be if seasonal_overlap were judged not on the
// raw series (R0, the rule) but on what remains after the entered periods and a constant (R1) or
// after the whole baseline (R2). It records no time. Writes bench/results/peak_periods.json.
//
//   node bench/peak_periods.mjs [--seeds N] [--first-seed F]   (from the repository root)
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { root } from "./lib/harness.mjs";
import { DEFINITIONS, SEED, engineCommit, fullRun, judged, modelOf, rates, runAll } from "./lib/trials.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../npm/src/settings.ts";

const CONTROLS = ["none", "truth", "found"];
const RULES = ["R0", "R1", "R2"];

// The trials with, per control, its series (null when there is none) and per rule whether each
// channel overlaps the season; and what was found.
function readTrials(first, count) {
  const script = `
import json, math
import numpy as np

import model_reference as model
import reliability_reference as reliability
import synthetic
import transform_reference as transform

def rest(x, design):
    x = np.asarray(x, float)
    if design is None:
        return x
    beta, *_ = np.linalg.lstsq(design, x, rcond=None)
    return x - design @ beta

out = []
seeds = range(${first}, ${first} + ${count ?? "synthetic.TRIAL_SEEDS"})
for k in synthetic.TRIAL_KINDS:
    for f in synthetic.TRIAL_EFFECTS:
        for s in seeds:
            d = synthetic.trial(k, f, s)
            t, ppy = len(d["kpi"]), d["periods_per_year"]
            p = math.floor(ppy)
            runs = reliability.recurring_peaks(d["kpi"], ppy)
            bins = {(a + i) % p for a, n in runs for i in range(n)}
            found = np.array([1.0 if i % p in bins else 0.0 for i in range(t)])
            truth = synthetic.trial_peaks(k)
            has_peaks = synthetic.TRIAL_KINDS[k]["peaks"] > 0
            controls = {"none": None, "truth": truth if has_peaks else None, "found": found if bins else None}
            config = model.default_config(t, ppy)
            base = [transform.knot_design(t, config["n_knots"])]
            if config["fourier_order"] > 0:
                base.append(transform.fourier_design(t, ppy, config["fourier_order"]))
            base = np.column_stack(base)
            overlap = {}
            for v, c in controls.items():
                if c is None and v != "none":
                    continue
                extra = [] if c is None else [c[:, None]]
                designs = {"R0": None, "R1": np.column_stack([np.ones((t, 1))] + extra), "R2": np.column_stack([base] + extra)}
                overlap[v] = {}
                for rule, design in designs.items():
                    kpi_share = reliability.calendar_share(rest(d["kpi"], design), ppy)
                    overlap[v][rule] = [bool(kpi_share >= reliability.SEASON_OVERLAP and reliability.calendar_share(rest(d["spend"][:, i], design), ppy) >= reliability.SEASON_OVERLAP) for i in range(d["spend"].shape[1])]
            d["controls"] = {v: (None if c is None else c.tolist()) for v, c in controls.items()}
            d["overlap"] = overlap
            d["found"] = {"runs": [list(r) for r in runs], "peak_periods": int(truth.sum()) if has_peaks else 0,
                          "covered": int((found * truth).sum()) if has_peaks else 0,
                          "others": int((found * (1 - truth)).sum()) if has_peaks else int(found.sum())}
            d["spend"] = d["spend"].T.tolist(); d["kpi"] = d["kpi"].tolist()
            out.append(d)
print(json.dumps({"seeds": [seeds.start, seeds.stop - 1], "trials": out}))`;
  return JSON.parse(execFileSync("python3", ["-c", script], { cwd: join(root, "bench/reference"), encoding: "utf8", maxBuffer: 1 << 28 }));
}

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

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (trial) => parentPort.postMessage(runTrial(e, trial)));
} else {
  const option = (name, fallback) => {
    const at = process.argv.indexOf(name);
    return at < 0 ? fallback : Number(process.argv[at + 1]);
  };
  const first = option("--first-seed", 0);
  const count = option("--seeds", null);
  if (!(first >= 0 && first + (count ?? 5) <= 100)) throw new RangeError("trials: seeds run from 0 to 99");
  const { seeds, trials } = readTrials(first, count);
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const done = await runAll(new URL(import.meta.url), trials, { wasm: join(root, "npm/dist/engine.wasm") }, (progress, r) => console.log(`${progress} ${r.name}`));

  // MODEL.md "Reliability labels": low when the data level is low or a flag lowers to low, else
  // medium with any flag, else high (LOW_FLAGS of the reference).
  const LOW_FLAGS = ["prior_dominated", "wide_interval", "not_converged", "reported_outcome", "many_divergent_transitions", "seasonal_overlap", "season_unchecked", "small_effect"];
  const labelOf = (level, flags) => (level === "low" || flags.some((f) => LOW_FLAGS.includes(f)) ? "low" : flags.length > 0 ? "medium" : "high");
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
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: engineCommit(),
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
  writeFileSync(join(root, "bench/results/peak_periods.json"), JSON.stringify(out, null, 1) + "\n");
  for (const r of results) {
    const a = r.all;
    const c = r.trials_with_every_control;
    console.log(`${r.control.padEnd(6)} ${r.rule} | all: high ${a.labels.high} wrong among high ${a.wrong_among_high} wrong ${a.wrong} right ${a.right} | shared: high ${c.labels.high} wrong among high ${c.wrong_among_high} wrong ${c.wrong} right ${c.right}`);
  }
  console.log(`labels reproduced from flags: ${verify}`);
  console.log("bench/results/peak_periods.json");
}
