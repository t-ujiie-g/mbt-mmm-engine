// A control that is the KPI again (PROGRESS.md "KPI とほぼ同じ列が外部要因に入る"): what entering
// it does to the labels, and what could tell it apart before a run. Weekly trials of
// bench/labels.mjs and event trials of bench/event_labels.mjs are run as the application runs them,
// without a control ("none"), with the KPI plus noise as one (synthetic.kpi_like_control, at the
// correlations of synthetic.KPI_LIKE_CORRELATIONS) and, for the weekly types whose KPI has peaks,
// with the true periods of the peaks ("peaks": a control that truly drives the KPI, which a rule
// must not catch). Per control the rates of bench/labels.mjs (channels) or bench/event_labels.mjs
// (events) under the engine's labels, the measures of synthetic.control_measures, and for each
// candidate rule (a measure at or above a threshold caps the label) how many controls it catches
// and the rates with the label capped at medium or low. It records no time: runs go in parallel
// threads. Writes bench/results/kpi_like.json.
//
//   node bench/kpi_like.mjs [--seeds N] [--event-seeds M] [--limit L]   (from the repository root; builds npm/ first)
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { root } from "./lib/harness.mjs";
import { DEFINITIONS, SEED, engineCommit, fullRun, judged, modelOf, rates, runAll } from "./lib/trials.mjs";
import { WINDOW_SAMPLER, evaluated, rates as eventRates } from "./lib/event.mjs";
import * as glue from "../engine_worker/js/engine.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../npm/src/settings.ts";

const MEASURES = ["level", "log", "change", "rest"];
const THRESHOLDS = [0.9, 0.95, 0.97, 0.98, 0.99];
const EVENT_KINDS = ["base", "no_season"];
const EVENT_CORRELATIONS = [0.999, 0.99, 0.95, 0.8];

// The weekly and event trials with their controls: per control its name, series and measures.
function readAll(seeds, eventSeeds) {
  const script = `
import json, datetime as dt
import synthetic as s

def controls(kpi, ppy, extra, first_weekday=-1, rs=s.KPI_LIKE_CORRELATIONS, seed=0):
    out = [{"name": "none", "series": None, "measures": None}]
    for r in rs:
        x = s.kpi_like_control(kpi, r, seed)
        out.append({"name": f"r{r}", "series": x.tolist(), "measures": s.control_measures(kpi, x, ppy, first_weekday)})
    for name, x in extra:
        out.append({"name": name, "series": x.tolist(), "measures": s.control_measures(kpi, x, ppy, first_weekday)})
    return out

weekly = []
for k in s.TRIAL_KINDS:
    for f in s.TRIAL_EFFECTS:
        for seed in range(${seeds}):
            d = s.trial(k, f, seed)
            extra = [("peaks", s.trial_peaks(k))] if s.TRIAL_KINDS[k]["peaks"] > 0 else []
            d["controls"] = controls(d["kpi"], d["periods_per_year"], extra, seed=seed)
            d["spend"] = d["spend"].T.tolist(); d["kpi"] = d["kpi"].tolist(); d.pop("contribution")
            weekly.append(d)
events = []
for k in ${JSON.stringify(EVENT_KINDS)}:
    for f in s.EVENT_LIFTS:
        for seed in range(${eventSeeds}):
            d = s.event_trial(k, f, seed)
            fw = dt.date.fromisoformat(d["dates"][0]).weekday()
            d["controls"] = controls(d["kpi"], 365.25, [], fw, ${JSON.stringify(EVENT_CORRELATIONS)}, seed)
            d["kpi"] = d["kpi"].tolist(); d["spend"] = d["spend"].tolist(); d.pop("true")
            events.append(d)
print(json.dumps({"weekly": weekly, "events": events}))`;
  return JSON.parse(execFileSync("python3", ["-c", script], { cwd: join(root, "bench/reference"), encoding: "utf8", maxBuffer: 1 << 29 }));
}

// One trial under one control: per channel its label and what it got right, or the event's
// multiplier, its check windows and its label.
function run(e, job) {
  const { type, trial, control } = job;
  const head = { type, name: trial.name, kind: trial.kind, control: control.name, measures: control.measures };
  if (type === "weekly") {
    const model = modelOf(e, trial);
    const results = fullRun(e, control.series === null ? model : { ...model, controls: [control.series] });
    return {
      ...head,
      effect: trial.effect,
      data_level: results.run.data_level,
      channels: results.channels.map((c, i) => ({
        label: c.reliability.label,
        flags: c.reliability.flags,
        roi: { q05: c.roi.q05, q50: c.roi.q50, q95: c.roi.q95 },
        ...judged(trial.true.roi[i], c.roi),
      })),
    };
  }
  const r = evaluated(e, trial, control.series === null ? [] : [control.series]);
  const label = glue.eventLabel(e, r.days_fitted, 365.25, r.checks.map((c) => [c.engine.q05, c.engine.q95]));
  return { ...head, lift: trial.lift, days_fitted: r.days_fitted, event: r.event, checks: r.checks, label: label.label, flags: label.flags };
}

const LEVELS = ["high", "medium", "low"];
const capped = (label, cap) => (LEVELS.indexOf(label) < LEVELS.indexOf(cap) ? cap : label);

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (job) => parentPort.postMessage(run(e, job)));
} else {
  const option = (name, fallback) => {
    const at = process.argv.indexOf(name);
    return at < 0 ? fallback : Number(process.argv[at + 1]);
  };
  const seeds = option("--seeds", 3);
  const eventSeeds = option("--event-seeds", 2);
  const { weekly, events } = readAll(seeds, eventSeeds);
  const strip = (t) => ({ ...t, controls: undefined });
  const limit = option("--limit", null);
  const all = [
    // The event trials first: each takes the longest.
    ...events.flatMap((t) => t.controls.map((control) => ({ type: "event", trial: strip(t), control }))),
    ...weekly.flatMap((t) => t.controls.map((control) => ({ type: "weekly", trial: strip(t), control }))),
  ];
  // --limit N: the first N runs of each type only, to try the script.
  const jobs = limit === null ? all : [...all.filter((j) => j.type === "event").slice(0, limit), ...all.filter((j) => j.type === "weekly").slice(0, limit)];
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const done = await runAll(new URL(import.meta.url), jobs, { wasm: join(root, "npm/dist/engine.wasm") }, (progress, r) =>
    console.log(`${progress} ${r.type} ${r.name} ${r.control}: ${r.type === "weekly" ? r.channels.map((c) => `${c.label}${c.wrong ? "×" : ""}`).join(" ") : `${r.label} ${r.event.engine.q50.toFixed(2)} (truth ${r.event.engine.truth.toFixed(2)})${r.event.engine.covered ? "" : "×"}`}`),
  );

  const names = [...new Set(done.map((r) => r.control))];
  const caught = (r, measure, threshold) => r.measures !== null && r.measures[measure] >= threshold;
  const summary = (list) => {
    const out = {};
    for (const m of MEASURES) {
      const v = list.filter((r) => r.measures !== null).map((r) => r.measures[m]).sort((a, b) => a - b);
      out[m] = v.length === 0 ? null : { min: v[0], median: v[Math.floor(v.length / 2)], max: v[v.length - 1] };
    }
    return out;
  };
  const weeklyRows = (list, cap = null) => list.flatMap((r) => r.channels.map((c) => ({ ...c, label: cap === null ? c.label : capped(c.label, cap) })));
  const eventRows = (list, cap = null) => list.map((r) => ({ kind: r.kind, lift: r.lift, label: cap === null ? r.label : capped(r.label, cap), engine: r.event.engine }));

  const byControl = (type) =>
    Object.fromEntries(
      names
        .map((n) => [n, done.filter((r) => r.type === type && r.control === n)])
        .filter(([, list]) => list.length > 0)
        .map(([n, list]) => [
          n,
          {
            runs: list.length,
            measures: summary(list),
            ...(type === "weekly"
              ? { all: rates(weeklyRows(list)), by_effect: Object.fromEntries(["large", "small"].map((f) => [f, rates(weeklyRows(list.filter((r) => r.effect === f)))])) }
              : { all: eventRates(eventRows(list)) }),
          },
        ]),
    );

  // A candidate rule: a control whose measure is at or above the threshold caps the labels of its
  // run. Per rule, how many runs of each control it catches, and the rates over every run with a
  // control when the cap is medium or low.
  const withControl = done.filter((r) => r.control !== "none");
  const candidates = [];
  for (const m of MEASURES) {
    for (const threshold of THRESHOLDS) {
      const catches = Object.fromEntries(names.filter((n) => n !== "none").map((n) => [n, done.filter((r) => r.control === n && caught(r, m, threshold)).length]));
      const under = (cap) => {
        const keep = (r) => (caught(r, m, threshold) ? cap : null);
        const w = withControl.filter((r) => r.type === "weekly");
        const ev = withControl.filter((r) => r.type === "event");
        return {
          weekly: rates(w.flatMap((r) => weeklyRows([r], keep(r)))),
          events: eventRates(ev.flatMap((r) => eventRows([r], keep(r)))),
        };
      };
      candidates.push({ measure: m, threshold, catches, medium: under("medium"), low: under("low") });
    }
  }
  const out = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: engineCommit(),
    samplers: { weekly: { ...DEFAULT_SAMPLER, seed: SEED }, event: { ...DEFAULT_SAMPLER, seed: SEED }, checks: { ...WINDOW_SAMPLER, seed: SEED } },
    trials: { weekly: weekly.length, weekly_seeds: seeds, events: events.length, event_kinds: EVENT_KINDS, event_seeds: eventSeeds },
    controls: {
      none: "no control",
      r: "the KPI plus a normal noise, correlation with the KPI about the number (synthetic.kpi_like_control)",
      peaks: "the true periods of the KPI's peaks (synthetic.trial_peaks), for the weekly types whose KPI has them",
    },
    measures: {
      level: "correlation of the control and the KPI",
      log: "correlation of their logs (of 1 plus each)",
      change: "correlation of their changes from one period to the next",
      rest: "correlation of what remains of each after the default baseline (knots, Fourier terms, weekday columns for days)",
    },
    definitions: { ...DEFINITIONS, event_rates: "as bench/event_labels.mjs" },
    weekly: byControl("weekly"),
    events: byControl("event"),
    candidates,
    runs: done,
  };
  writeFileSync(join(root, "bench/results/kpi_like.json"), JSON.stringify(out, null, 1) + "\n");
  for (const [n, r] of Object.entries(out.weekly)) console.log(`weekly ${n.padEnd(7)} high ${r.all.labels.high} wrong among high ${r.all.wrong_among_high} among high or medium ${r.all.wrong_among_high_or_medium} | level ${r.measures.level?.median?.toFixed(3) ?? "-"}`);
  for (const [n, r] of Object.entries(out.events)) console.log(`event  ${n.padEnd(7)} ${JSON.stringify(r.all)}`);
  console.log("bench/results/kpi_like.json");
}
