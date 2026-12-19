// The layers (Phase 10): every trial of bench/reference/synthetic.py with each of its three
// channels split into two media (synthetic.layered_trial, true values known for each layer), run
// as the application runs a model (bench/lib/trials.mjs: the default priors or the count prior,
// the default baseline, the default sampler) once per layer: the six media, the three groups (their
// media's spend summed), and all advertising as one channel. Each layer's ROI and label is set
// against its truth. Besides, from the draws of a run, what it could say about the layers above:
// the ROI of the total summed within the group run; the ROI of each group and of the total summed
// within the media run, and the correlation of the two media of each group (log ROI, the draws of
// every chain pooled), how much they trade off. It records no time. Writes
// bench/results/layers.json.
//
//   node bench/layers.mjs   (from the repository root; builds npm/ first)
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { execFileSync } from "node:child_process";
import { root } from "./lib/harness.mjs";
import { DEFINITIONS, SEED, engineCommit, judged, modelOf, rates, readLayeredTrials, runAll } from "./lib/trials.mjs";
import * as glue from "../engine_worker/js/engine.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../npm/src/settings.ts";

const LAYERS = ["media", "group", "total"];
const sum = (xs) => xs.reduce((a, b) => a + b, 0);

// NumPy's default quantile: linear interpolation at position q (n - 1) of the sorted values.
function quantile(sorted, q) {
  const at = q * (sorted.length - 1);
  const lo = Math.floor(at);
  const hi = Math.min(lo + 1, sorted.length - 1);
  return sorted[lo] + (at - lo) * (sorted[hi] - sorted[lo]);
}

function correlation(a, b) {
  const ma = sum(a) / a.length;
  const mb = sum(b) / b.length;
  let ab = 0;
  let aa = 0;
  let bb = 0;
  for (let i = 0; i < a.length; i++) {
    ab += (a[i] - ma) * (b[i] - mb);
    aa += (a[i] - ma) ** 2;
    bb += (b[i] - mb) ** 2;
  }
  return ab / Math.sqrt(aa * bb);
}

// The spend series of each channel of `layer`: the media as they are, or summed over `members`.
function layerSpend(trial, layer) {
  if (layer === "media") return trial.spend;
  const members = layer === "group" ? trial.groups.map((_, g) => trial.group_of.flatMap((h, m) => (h === g ? [m] : []))) : [trial.media.map((_, m) => m)];
  return members.map((ms) => trial.kpi.map((_, t) => sum(ms.map((m) => trial.spend[m][t]))));
}

// The full run of `model` (as fullRun of bench/lib/trials.mjs), also returning the log ROI draws
// of every channel, every chain pooled: the effect is the first C coordinates (MODEL.md "Priors").
function runWithDraws(e, model) {
  glue.build(e, model);
  const chains = [];
  for (let c = 0; c < DEFAULT_SAMPLER.chains; c++) {
    chains.push(glue.chain(e, { seed: SEED, chain: c, warmup: DEFAULT_SAMPLER.warmup, draws: DEFAULT_SAMPLER.draws, targetAccept: DEFAULT_SAMPLER.targetAccept }));
  }
  const C = model.channels.length;
  const n = chains[0].draws.length / DEFAULT_SAMPLER.draws;
  const logRoi = Array.from({ length: C }, (_, c) => chains.flatMap((ch) => Array.from({ length: DEFAULT_SAMPLER.draws }, (_, d) => ch.draws[d * n + c])));
  glue.build(e, model);
  return { results: glue.summarise(e, chains, [...DEFAULT_MULTIPLIERS], model.kpi.length, C), logRoi };
}

// The ROI of the channels `members` together, draw by draw, from the media run's log ROI draws.
function summedRoi(logRoi, totals, members) {
  const spend = sum(members.map((m) => totals[m]));
  const draws = logRoi[0].map((_, d) => sum(members.map((m) => Math.exp(logRoi[m][d]) * totals[m])) / spend).sort((a, b) => a - b);
  return { q05: quantile(draws, 0.05), q50: quantile(draws, 0.5), q95: quantile(draws, 0.95) };
}

function runTrial(e, trial) {
  const truth = { media: trial.true.media_roi, group: trial.true.group_roi, total: [trial.true.total_roi] };
  const names = { media: trial.media, group: trial.groups, total: ["all"] };
  const layers = {};
  let mediaDraws = null;
  let groupDraws = null;
  for (const layer of LAYERS) {
    const spend = layerSpend(trial, layer);
    const { results, logRoi } = runWithDraws(e, modelOf(e, { ...trial, spend }));
    if (layer === "media") mediaDraws = logRoi;
    if (layer === "group") groupDraws = logRoi;
    layers[layer] = {
      run: { data_level: results.run.data_level, flags: results.run.flags, divergent: results.run.divergent },
      channels: results.channels.map((c, i) => {
        const { q05, q50, q95 } = c.roi;
        return {
          name: names[layer][i],
          true_roi: truth[layer][i],
          roi: { q05, q50, q95 },
          label: c.reliability.label,
          flags: c.reliability.flags,
          max_correlation: c.reliability.max_correlation,
          ...judged(truth[layer][i], c.roi),
        };
      }),
    };
  }
  const totals = trial.spend.map(sum);
  const groupsOf = trial.groups.map((_, g) => trial.group_of.flatMap((h, m) => (h === g ? [m] : [])));
  const fromMedia = {
    group: groupsOf.map((ms, g) => {
      const roi = summedRoi(mediaDraws, totals, ms);
      return { name: trial.groups[g], true_roi: truth.group[g], roi, ...judged(truth.group[g], roi) };
    }),
    total: [(() => {
      const roi = summedRoi(mediaDraws, totals, trial.media.map((_, m) => m));
      return { name: "all", true_roi: truth.total[0], roi, ...judged(truth.total[0], roi) };
    })()],
  };
  // The total summed within the group run, the layer the total is closest to that still has a
  // channel per carryover and saturation.
  const groupTotals = layerSpend(trial, "group").map(sum);
  const fromGroups = {
    total: [(() => {
      const roi = summedRoi(groupDraws, groupTotals, trial.groups.map((_, g) => g));
      return { name: "all", true_roi: truth.total[0], roi, ...judged(truth.total[0], roi) };
    })()],
  };
  const pairs = groupsOf.map((ms, g) => {
    const media = layers.media.channels;
    return {
      group: trial.groups[g],
      log_roi_correlation: Math.round(1000 * correlation(mediaDraws[ms[0]], mediaDraws[ms[1]])) / 1000,
      media_wrong: ms.filter((m) => media[m].wrong).length,
      media_labels: ms.map((m) => media[m].label),
      sum_wrong: fromMedia.group[g].wrong,
      group_run_wrong: layers.group.channels[g].wrong,
    };
  });
  return { name: trial.name, kind: trial.kind, effect: trial.effect, periods: trial.kpi.length, layers, from_media: fromMedia, from_groups: fromGroups, pairs };
}

// Counts of the pairs of media in a group by the correlation of their log ROI draws.
function pairRates(pairs) {
  const bands = [["below -0.5", (r) => r < -0.5], ["-0.5 to -0.2", (r) => r >= -0.5 && r < -0.2], ["-0.2 and above", (r) => r >= -0.2]];
  return Object.fromEntries(
    bands.map(([band, keep]) => {
      const ps = pairs.filter((p) => keep(p.log_roi_correlation));
      return [band, { pairs: ps.length, a_medium_wrong: ps.filter((p) => p.media_wrong > 0).length, sum_wrong: ps.filter((p) => p.sum_wrong).length, group_run_wrong: ps.filter((p) => p.group_run_wrong).length }];
    }),
  );
}

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (trial) => parentPort.postMessage(runTrial(e, trial)));
} else {
  const trials = readLayeredTrials();
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const wasm = join(root, "npm/dist/engine.wasm");
  const done = await runAll(new URL(import.meta.url), trials, { wasm }, (progress, result) => {
    const line = LAYERS.map((l) => `${l} ${result.layers[l].channels.map((c) => `${c.label}${c.wrong ? "(wrong)" : ""}`).join(" ")}`).join(" | ");
    console.log(`${progress} ${result.name}: ${line}`);
  });

  const kinds = [...new Set(done.map((t) => t.kind))];
  const effects = [...new Set(done.map((t) => t.effect))];
  const of = (layer, keep) => done.filter(keep).flatMap((t) => t.layers[layer].channels);
  const perLayer = (keep) => Object.fromEntries(LAYERS.map((l) => [l, rates(of(l, keep))]));
  // A sum of draws carries no label of its own: only what it got right is counted.
  const summed = (layer, keep) => {
    const rows = done.filter(keep).flatMap((t) => t.from_media[layer]);
    return { channels: rows.length, missed: rows.filter((r) => r.missed).length, wrong: rows.filter((r) => r.wrong).length, right: rows.filter((r) => r.right).length };
  };
  const pairs = done.flatMap((t) => t.pairs);
  const summedGroups = (keep) => {
    const rows = done.filter(keep).flatMap((t) => t.from_groups.total);
    return { channels: rows.length, missed: rows.filter((r) => r.missed).length, wrong: rows.filter((r) => r.wrong).length, right: rows.filter((r) => r.right).length };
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
    summed_from_media: {
      all: { group: summed("group", () => true), total: summed("total", () => true) },
      by_effect: Object.fromEntries(effects.map((f) => [f, { group: summed("group", (t) => t.effect === f), total: summed("total", (t) => t.effect === f) }])),
    },
    total_summed_from_groups: { all: summedGroups(() => true), by_effect: Object.fromEntries(effects.map((f) => [f, summedGroups((t) => t.effect === f)])) },
    pairs: { all: pairRates(pairs), by_effect: Object.fromEntries(effects.map((f) => [f, pairRates(done.filter((t) => t.effect === f).flatMap((t) => t.pairs))])) },
    runs: done,
  };
  writeFileSync(join(root, "bench/results/layers.json"), JSON.stringify(out, null, 1) + "\n");
  for (const l of LAYERS) console.log(l, JSON.stringify(out.all[l]));
  console.log("summed from media", JSON.stringify(out.summed_from_media.all));
  console.log("total summed from groups", JSON.stringify(out.total_summed_from_groups.all));
  console.log("pairs", JSON.stringify(out.pairs.all));
  console.log("bench/results/layers.json");
}
