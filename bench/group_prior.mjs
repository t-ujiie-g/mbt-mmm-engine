// Whether correlating the log ROIs of the media of a group (MODEL.md "Groups of media",
// `group_rho`) does better than independent priors, on every layered trial of
// bench/reference/synthetic.py run as bench/layer_labels.mjs runs it: one run of the three groups,
// and one run of the six media, each given its group, for each RHOS (0: independent), on the baseline the datasets carry (`fixtureConfig`). Per value,
// the media layer's rates of bench/labels.mjs with the labels held to their groups' and with their
// own, overall and by type; how far the medians are from the true ROI and how wide the intervals
// are; and the groups in which two media trade off. It records no time. Writes
// bench/results/group_prior.json.
//
//   node bench/group_prior.mjs   (from the repository root; builds npm/ first)
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { execFileSync } from "node:child_process";
import { fixtureConfig, root } from "./lib/harness.mjs";
import { DEFINITIONS, SEED, engineCommit, judged, modelOf, rates, readLayeredTrials, runAll } from "./lib/trials.mjs";
import * as glue from "../engine_worker/js/engine.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { groupModel, layered, mediaModel } from "../npm/src/layers.ts";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../npm/src/settings.ts";

const RHOS = [0, 0.3, 0.5, 0.7, 0.9];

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
  const config = fixtureConfig(trial.kpi.length, trial.periods_per_year);
  const base = modelOf(e, trial, config);
  base.channels.forEach((c, i) => (c.name = trial.media[i]));
  const summed = groupModel(base, grouping);
  const groupsModel = modelOf(e, { ...trial, spend: summed.channels.map((c) => c.spend) }, config);
  groupsModel.channels.forEach((c, g) => (c.name = summed.channels[g].name));
  const groups = run(e, groupsModel);
  const byRho = {};
  for (const rho of RHOS) {
    const media = run(e, { ...mediaModel(base, grouping), config: { ...config, group_rho: rho } });
    const got = layered(media, groups, grouping);
    byRho[rho] = {
      media: got.media.map((m, i) => ({
        roi: { q05: m.roi.q05, q50: m.roi.q50, q95: m.roi.q95 },
        label: m.label,
        own_label: m.ownLabel,
        group: m.group,
        correlation: m.correlation,
        trades_off: m.flags.includes("trades_off"),
        ...judged(trial.true.media_roi[i], m.roi),
      })),
      pooled: got.groups.map((g, k) => ({ trades_off: g.tradesOff, ...judged(trial.true.group_roi[k], g.mediaRoi) })),
    };
  }
  return { name: trial.name, kind: trial.kind, effect: trial.effect, true_roi: trial.true.media_roi, by_rho: byRho };
}

// The median of `values`, and the 90% point.
function quantiles(values) {
  const sorted = [...values].sort((a, b) => a - b);
  const at = (q) => Math.round(1000 * sorted[Math.min(sorted.length - 1, Math.floor(q * sorted.length))]) / 1000;
  return { median: at(0.5), q90: at(0.9) };
}

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (trial) => parentPort.postMessage(runTrial(e, trial)));
} else {
  const trials = readLayeredTrials();
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const done = await runAll(new URL(import.meta.url), trials, { wasm: join(root, "npm/dist/engine.wasm") }, (progress, r) => console.log(`${progress} ${r.name}`));

  const kinds = [...new Set(done.map((t) => t.kind))];
  const rowsOf = (rho) =>
    done.flatMap((t) => t.by_rho[rho].media.map((m, i) => ({ ...m, kind: t.kind, error: Math.abs(Math.log(m.roi.q50 / t.true_roi[i])), width: m.roi.q95 / m.roi.q05 })));
  const summary = (rows) => ({
    ...rates(rows),
    own_labels: rates(rows.map((r) => ({ ...r, label: r.own_label }))),
    log_error: quantiles(rows.map((r) => r.error)),
    interval_ratio: quantiles(rows.map((r) => r.width)),
    trades_off: rows.filter((r) => r.trades_off).length,
  });
  const byRho = Object.fromEntries(
    RHOS.map((rho) => {
      const rows = rowsOf(rho);
      const pooled = done.flatMap((t) => t.by_rho[rho].pooled.filter((g) => g.trades_off));
      return [
        rho,
        {
          ...summary(rows),
          trading_groups: { groups: pooled.length, pooled_wrong: pooled.filter((g) => g.wrong).length },
          by_type: Object.fromEntries(kinds.map((k) => [k, summary(rows.filter((r) => r.kind === k))])),
        },
      ];
    }),
  );
  const out = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: engineCommit(),
    sampler: { ...DEFAULT_SAMPLER, seed: SEED },
    rhos: RHOS,
    definitions: {
      ...DEFINITIONS,
      label: "a medium's label held to its group's (MODEL.md \"Layers\"); own_labels: its own",
      log_error: "|log(median ROI / true ROI)| over the media: median and 90% point",
      interval_ratio: "q95 / q05 of the ROI over the media: median and 90% point",
      trades_off: "the media flagged trades_off",
    },
    by_rho: byRho,
    runs: done,
  };
  writeFileSync(join(root, "bench/results/group_prior.json"), JSON.stringify(out, null, 1) + "\n");
  for (const [rho, r] of Object.entries(byRho)) {
    const o = r.own_labels;
    console.log(
      `rho ${rho}: high ${r.labels.high} medium ${r.labels.medium} | wrong among high ${r.wrong_among_high} | among high+medium ${r.wrong_among_high_or_medium} | right not high ${r.right_not_high} | right ${r.right} wrong ${r.wrong} | own: high ${o.labels.high} wrong among high ${o.wrong_among_high} right not high ${o.right_not_high} | log error ${r.log_error.median} | interval ${r.interval_ratio.median} | trades off ${r.trades_off}`,
    );
  }
  console.log("bench/results/group_prior.json");
}
