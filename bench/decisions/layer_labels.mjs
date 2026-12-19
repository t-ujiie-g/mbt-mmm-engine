// The labels of the layers as decided: every layered trial run as the application runs an
// analysis in layers (a run of the media, a run of the groups).
//   node bench/decisions/layer_labels.mjs
import { isMainThread } from "node:worker_threads";
import { writeResult } from "../lib/results.mjs";
import { DEFINITIONS, SEED, answerJobs, fullRunWithLayers, judged, modelOf, rates, readLayeredTrials, runAll } from "../lib/trials.mjs";
import { groupModel, layered, mediaModel } from "../../npm/src/layers.ts";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const LAYERS = ["media", "group", "all"];

function runTrial(e, trial) {
  const grouping = { groupOf: trial.group_of, names: trial.groups };
  const base = modelOf(e, trial);
  base.channels.forEach((c, i) => (c.name = trial.media[i]));
  const media = fullRunWithLayers(e, mediaModel(base, grouping));
  const summed = groupModel(base, grouping);
  // The prior of a count KPI, made again for the groups' spend (modelOf does it for any spend).
  const groupsModel = modelOf(e, { ...trial, spend: summed.channels.map((c) => c.spend) });
  groupsModel.channels.forEach((c, g) => (c.name = summed.channels[g].name));
  const groups = fullRunWithLayers(e, groupsModel);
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

if (!isMainThread) answerJobs(runTrial);
else {
  const trials = readLayeredTrials();
  const done = await runAll(new URL(import.meta.url), trials, (progress, result) => {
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
  for (const f of effects) for (const l of LAYERS) console.log(f, l, JSON.stringify(out.by_effect[f][l]));
  console.log("media, own labels", JSON.stringify(out.media_own_labels));
  console.log("trading groups", JSON.stringify(out.trading_groups));
  writeResult("layer_labels", out);
}

