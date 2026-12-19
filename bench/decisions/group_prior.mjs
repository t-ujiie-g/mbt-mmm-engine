// Whether correlating the log ROIs of the media of a group (`group_rho`) does better than
// independent priors, on every layered trial.
//   node bench/decisions/group_prior.mjs
import { isMainThread } from "node:worker_threads";
import { fixtureConfig } from "../lib/harness.mjs";
import { writeResult } from "../lib/results.mjs";
import { medianAndQ90 } from "../lib/stats.mjs";
import { DEFINITIONS, SEED, answerJobs, fullRunWithLayers, judged, modelOf, rates, readLayeredTrials, runAll } from "../lib/trials.mjs";
import { groupModel, layered, mediaModel } from "../../npm/src/layers.ts";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const RHOS = [0, 0.3, 0.5, 0.7, 0.9];

function runTrial(e, trial) {
  const grouping = { groupOf: trial.group_of, names: trial.groups };
  const config = fixtureConfig(trial.kpi.length, trial.periods_per_year);
  const base = modelOf(e, trial, config);
  base.channels.forEach((c, i) => (c.name = trial.media[i]));
  const summed = groupModel(base, grouping);
  const groupsModel = modelOf(e, { ...trial, spend: summed.channels.map((c) => c.spend) }, config);
  groupsModel.channels.forEach((c, g) => (c.name = summed.channels[g].name));
  const groups = fullRunWithLayers(e, groupsModel);
  const byRho = {};
  for (const rho of RHOS) {
    const media = fullRunWithLayers(e, { ...mediaModel(base, grouping), config: { ...config, group_rho: rho } });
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

if (!isMainThread) answerJobs(runTrial);
else {
  const trials = readLayeredTrials();
  const done = await runAll(new URL(import.meta.url), trials, (progress, r) => console.log(`${progress} ${r.name}`));

  const kinds = [...new Set(done.map((t) => t.kind))];
  const rowsOf = (rho) =>
    done.flatMap((t) => t.by_rho[rho].media.map((m, i) => ({ ...m, kind: t.kind, error: Math.abs(Math.log(m.roi.q50 / t.true_roi[i])), width: m.roi.q95 / m.roi.q05 })));
  const summary = (rows) => ({
    ...rates(rows),
    own_labels: rates(rows.map((r) => ({ ...r, label: r.own_label }))),
    log_error: medianAndQ90(rows.map((r) => r.error)),
    interval_ratio: medianAndQ90(rows.map((r) => r.width)),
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
  for (const [rho, r] of Object.entries(byRho)) {
    const o = r.own_labels;
    console.log(
      `rho ${rho}: high ${r.labels.high} medium ${r.labels.medium} | wrong among high ${r.wrong_among_high} | among high+medium ${r.wrong_among_high_or_medium} | right not high ${r.right_not_high} | right ${r.right} wrong ${r.wrong} | own: high ${o.labels.high} wrong among high ${o.wrong_among_high} right not high ${o.right_not_high} | log error ${r.log_error.median} | interval ${r.interval_ratio.median} | trades off ${r.trades_off}`,
    );
  }
  writeResult("group_prior", out);
}
