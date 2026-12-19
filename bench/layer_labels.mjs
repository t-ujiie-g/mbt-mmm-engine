// The labels of the layers as decided (Phase 10, step 2; MODEL.md "Layers"): every layered trial
// of bench/reference/synthetic.py run as the application runs an analysis in layers, through the
// exports the workers call and the package's `groupModel`, `mediaModel` and `layered`: one run of
// the six media, each given its group, and one run of the three groups (their media's spend
// summed; for a count KPI the prior of the paid channels made again for the groups), each under
// the default priors, baseline and sampler, seed 1. All advertising is read from the run of the
// groups, each medium's label is held to its group's, and pairs of media that trade off are
// flagged. Each layer's ROI and label is set against its truth, and the rates are counted per
// layer as bench/labels.mjs counts them; for the flagged pairs, whether a medium and the pair's
// pooled ROI are wrong. It records no time. Writes bench/results/layer_labels.json.
//
//   node bench/layer_labels.mjs   (from the repository root; builds npm/ first)
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { execFileSync } from "node:child_process";
import { root } from "./lib/harness.mjs";
import { DEFINITIONS, SEED, engineCommit, judged, modelOf, rates, readLayeredTrials, runAll } from "./lib/trials.mjs";
import * as glue from "../engine_worker/js/engine.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { groupModel, layered, mediaModel } from "../npm/src/layers.ts";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../npm/src/settings.ts";

const LAYERS = ["media", "group", "all"];

// A full run of `model` as the package's worker summarises it: the summary and its layers.
function run(e, model) {
  glue.build(e, model);
  const chains = [];
  for (let c = 0; c < DEFAULT_SAMPLER.chains; c++) {
    chains.push(glue.chain(e, { seed: SEED, chain: c, warmup: DEFAULT_SAMPLER.warmup, draws: DEFAULT_SAMPLER.draws, targetAccept: DEFAULT_SAMPLER.targetAccept }));
  }
  glue.build(e, model);
  const C = model.channels.length;
  const results = glue.summarise(e, chains, [...DEFAULT_MULTIPLIERS], model.kpi.length, C);
  results.channels.forEach((c, i) => (c.name = model.channels[i].name));
  results.layers = glue.layers(e, model.channels.map((c) => c.group ?? -1), C);
  return results;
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
  const got = layered(media, groups, grouping);
  const row = (name, truth, roi, label, extra = {}) => ({ name, true_roi: truth, roi: { q05: roi.q05, q50: roi.q50, q95: roi.q95 }, label, ...extra, ...judged(truth, roi) });
  return {
    name: trial.name,
    kind: trial.kind,
    effect: trial.effect,
    layers: {
      media: got.media.map((m, i) => row(m.name, trial.true.media_roi[i], m.roi, m.label, { group: m.group, own_label: m.ownLabel, flags: m.flags, partner: m.partner, correlation: m.correlation })),
      group: got.groups.map((g, k) => row(g.name, trial.true.group_roi[k], g.roi, g.label, { trades_off: g.tradesOff, media_roi: judged(trial.true.group_roi[k], g.mediaRoi) })),
      all: [row("all", trial.true.total_roi, got.all.roi, got.all.label)],
    },
  };
}

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (trial) => parentPort.postMessage(runTrial(e, trial)));
} else {
  const trials = readLayeredTrials();
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const wasm = join(root, "npm/dist/engine.wasm");
  const done = await runAll(new URL(import.meta.url), trials, { wasm }, (progress, result) => {
    const line = LAYERS.map((l) => `${l} ${result.layers[l].map((c) => `${c.label}${c.wrong ? "(wrong)" : ""}`).join(" ")}`).join(" | ");
    console.log(`${progress} ${result.name}: ${line}`);
  });

  const kinds = [...new Set(done.map((t) => t.kind))];
  const effects = [...new Set(done.map((t) => t.effect))];
  const perLayer = (keep) => Object.fromEntries(LAYERS.map((l) => [l, rates(done.filter(keep).flatMap((t) => t.layers[l]))]));
  const ownLabels = (keep) => rates(done.filter(keep).flatMap((t) => t.layers.media.map((m) => ({ ...m, label: m.own_label }))));
  // The groups of the media run in which two media trade off: is a medium wrong, and the pair's pooled ROI?
  const pairs = (keep) => {
    const rows = done.filter(keep).flatMap((t) => t.layers.group.flatMap((g, k) => (g.trades_off ? [{ media: t.layers.media.filter((m) => m.group === k), pooled: g.media_roi }] : [])));
    return { groups: rows.length, a_medium_wrong: rows.filter((r) => r.media.some((m) => m.wrong)).length, pooled_wrong: rows.filter((r) => r.pooled.wrong).length };
  };
  const out = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: engineCommit(),
    sampler: { ...DEFAULT_SAMPLER, seed: SEED },
    definitions: DEFINITIONS,
    trials: done.length,
    all: perLayer(() => true),
    by_effect: Object.fromEntries(effects.map((f) => [f, perLayer((t) => t.effect === f)])),
    by_type: Object.fromEntries(kinds.map((k) => [k, Object.fromEntries(effects.map((f) => [f, perLayer((t) => t.kind === k && t.effect === f)]))])),
    media_own_labels: Object.fromEntries(effects.map((f) => [f, ownLabels((t) => t.effect === f)])),
    trading_groups: Object.fromEntries(effects.map((f) => [f, pairs((t) => t.effect === f)])),
    runs: done,
  };
  writeFileSync(join(root, "bench/results/layer_labels.json"), JSON.stringify(out, null, 1) + "\n");
  for (const f of effects) for (const l of LAYERS) console.log(f, l, JSON.stringify(out.by_effect[f][l]));
  console.log("media, own labels", JSON.stringify(out.media_own_labels));
  console.log("trading groups", JSON.stringify(out.trading_groups));
  console.log("bench/results/layer_labels.json");
}

