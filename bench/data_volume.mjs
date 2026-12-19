// The data-volume rule (MODEL.md "Reliability labels": `points_per_effect = T / (C + K)`, `low`
// below RATIO_LOW) against ways of counting the seasonal columns in K. Every trial of
// synthetic.volume_trials (two years of weeks, 1 to 3 groups of two media) is run once as the
// application runs an analysis in layers (as bench/layer_labels.mjs does: the run of the media and
// the run of the groups, default priors, baseline and sampler, seed 1). The labels are then made
// again under each way of counting, from each run's own flags (`label(data_level, flags)`), held
// across layers as `layered` holds them (a medium to its group's label, all advertising to the
// lowest group), and set against the truth. It records no time: trials run in parallel threads.
// Writes bench/results/data_volume.json.
//
//   node bench/data_volume.mjs   (from the repository root; builds npm/ first)
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { root } from "./lib/harness.mjs";
import { DEFINITIONS, SEED, engineCommit, judged, modelOf, rates, runAll } from "./lib/trials.mjs";
import * as glue from "../engine_worker/js/engine.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { groupModel, mediaModel } from "../npm/src/layers.ts";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../npm/src/settings.ts";

// MODEL.md "Reliability labels"; the reference's names.
const RATIO_LOW = 5;
const LOW_FLAGS = ["prior_dominated", "wide_interval", "not_converged", "reported_outcome", "reported_kpi", "many_divergent_transitions", "negative_baseline", "seasonal_overlap", "season_unchecked", "small_effect"];
const LAYERS = ["media", "group", "all"];
const RANK = { low: 0, medium: 1, high: 2 };

// The ways of counting K, from a run's baseline config. `shrunk` counts the pair of order k as
// its prior scale relative to the first pair's, k^-season_power ("Priors": Normal(0, s0 / k^p)).
const COUNTS = {
  current: (c) => c.n_knots + 2 * c.fourier_order,
  shrunk: (c) => c.n_knots + 2 * Array.from({ length: c.fourier_order }, (_, k) => (k + 1) ** -c.season_power).reduce((a, b) => a + b, 0),
  no_season: (c) => c.n_knots,
  no_rule: () => null,
};

function run(e, model) {
  glue.build(e, model);
  const chains = [];
  for (let c = 0; c < DEFAULT_SAMPLER.chains; c++) {
    chains.push(glue.chain(e, { seed: SEED, chain: c, warmup: DEFAULT_SAMPLER.warmup, draws: DEFAULT_SAMPLER.draws, targetAccept: DEFAULT_SAMPLER.targetAccept }));
  }
  glue.build(e, model);
  const C = model.channels.length;
  const results = glue.summarise(e, chains, [...DEFAULT_MULTIPLIERS], model.kpi.length, C);
  results.layers = glue.layers(e, model.channels.map((c) => c.group ?? -1), C);
  const config = glue.defaultConfig(e, model.kpi.length, model.periodsPerYear);
  return {
    periods: model.kpi.length,
    config,
    data_level: results.run.data_level,
    points_per_effect: results.run.points_per_effect,
    channels: results.channels.map((c) => ({ roi: { q05: c.roi.q05, q50: c.roi.q50, q95: c.roi.q95 }, label: c.reliability.label, flags: c.reliability.flags })),
    all: { q05: results.layers.all.roi.q05, q50: results.layers.all.roi.q50, q95: results.layers.all.roi.q95 },
  };
}

function runTrial(e, trial) {
  const grouping = { groupOf: trial.group_of, names: trial.groups };
  const base = modelOf(e, trial);
  base.channels.forEach((c, i) => (c.name = trial.media[i]));
  const media = run(e, mediaModel(base, grouping));
  const summed = groupModel(base, grouping);
  // The prior of a count KPI, made again for the groups' spend (modelOf does it for any spend).
  const groupsModel = modelOf(e, { ...trial, spend: summed.channels.map((c) => c.spend) });
  groupsModel.channels.forEach((c, g) => (c.name = summed.channels[g].name));
  const groups = run(e, groupsModel);
  return { name: trial.name, kind: trial.kind, effect: trial.effect, groups: trial.groups.length, group_of: trial.group_of, true: trial.true, media, groups_run: groups };
}

const levelOf = (ratio) => (ratio === null || ratio >= RATIO_LOW ? "not_low" : "low");
const labelOf = (level, flags) => (level === "low" || flags.some((f) => LOW_FLAGS.includes(f)) ? "low" : flags.length > 0 ? "medium" : "high");
const lower = (a, b) => (RANK[a] <= RANK[b] ? a : b);

// A run's channel labels under the way of counting `count`.
function relabel(r, count) {
  const k = count(r.config);
  const ratio = k === null ? null : r.periods / (r.channels.length + k);
  return { ratio, labels: r.channels.map((c) => labelOf(levelOf(ratio), c.flags)) };
}

// One trial's rows of each layer under `count`, judged against the truth.
function layersOf(t, count) {
  const m = relabel(t.media, count);
  const g = relabel(t.groups_run, count);
  const row = (truth, roi, label) => ({ label, ...judged(truth, roi) });
  return {
    ratios: { media: m.ratio, group: g.ratio },
    media: t.media.channels.map((c, i) => row(t.true.media_roi[i], c.roi, lower(m.labels[i], g.labels[t.group_of[i]]))),
    group: t.groups_run.channels.map((c, k) => row(t.true.group_roi[k], c.roi, g.labels[k])),
    all: [row(t.true.total_roi, t.groups_run.all, g.labels.reduce(lower))],
  };
}

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (trial) => parentPort.postMessage(runTrial(e, trial)));
} else {
  const script = [
    "import json, synthetic",
    "out = synthetic.volume_trials()",
    "for d in out: d['spend'] = d['spend'].T.tolist(); d['kpi'] = d['kpi'].tolist()",
    "print(json.dumps(out))",
  ].join("\n");
  const trials = JSON.parse(execFileSync("python3", ["-c", script], { cwd: join(root, "bench/reference"), encoding: "utf8", maxBuffer: 1 << 28 }));
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const wasm = join(root, "npm/dist/engine.wasm");
  const done = await runAll(new URL(import.meta.url), trials, { wasm }, (progress, result) => {
    console.log(`${progress} ${result.name}: media ${result.media.channels.map((c) => c.label).join(" ")} | groups ${result.groups_run.channels.map((c) => c.label).join(" ")}`);
  });

  // The labels made again under `current` are the engine's own.
  for (const t of done) {
    for (const r of [t.media, t.groups_run]) {
      const again = relabel(r, COUNTS.current);
      if (Math.abs(again.ratio - r.points_per_effect) > 1e-9 || again.labels.some((l, i) => l !== r.channels[i].label)) throw new Error(`${t.name}: the labels made again differ from the engine's`);
    }
  }

  const kinds = [...new Set(done.map((t) => t.kind))];
  const effects = [...new Set(done.map((t) => t.effect))];
  const sizes = [...new Set(done.map((t) => t.groups))];
  const perLayer = (rows) => Object.fromEntries(LAYERS.map((l) => [l, rates(rows.flatMap((r) => r[l]))]));
  const byCount = Object.fromEntries(
    Object.entries(COUNTS).map(([name, count]) => {
      const rows = done.map((t) => ({ t, ...layersOf(t, count) }));
      const pick = (keep) => perLayer(rows.filter((r) => keep(r.t)));
      return [
        name,
        {
          ratios: Object.fromEntries(sizes.map((g) => [`${g}_groups`, rows.find((r) => r.t.groups === g).ratios])),
          all: pick(() => true),
          by_effect: Object.fromEntries(effects.map((f) => [f, pick((t) => t.effect === f)])),
          by_groups: Object.fromEntries(sizes.map((g) => [`${g}_groups`, pick((t) => t.groups === g)])),
          by_type: Object.fromEntries(kinds.map((k) => [k, Object.fromEntries(effects.map((f) => [f, pick((t) => t.kind === k && t.effect === f)]))])),
        },
      ];
    }),
  );
  const out = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: engineCommit(),
    sampler: { ...DEFAULT_SAMPLER, seed: SEED },
    definitions: DEFINITIONS,
    counts: {
      current: "K = n_knots + 2 * fourier_order (as the engine counts it)",
      shrunk: "K = n_knots + 2 * sum over k = 1..fourier_order of k^-season_power",
      no_season: "K = n_knots",
      no_rule: "no data_level: the label from the flags alone",
    },
    trials: done.length,
    by_count: byCount,
    runs: done,
  };
  writeFileSync(join(root, "bench/results/data_volume.json"), JSON.stringify(out, null, 1) + "\n");
  for (const [name, r] of Object.entries(byCount)) {
    console.log(name, JSON.stringify(r.ratios));
    for (const f of effects) for (const l of LAYERS) console.log(" ", f, l, JSON.stringify(r.by_effect[f][l]));
  }
  console.log("bench/results/data_volume.json");
}
